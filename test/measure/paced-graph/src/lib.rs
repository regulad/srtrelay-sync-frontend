//! What the senders share (`omt-send`, `vcam-send`; AGENTS.md, "Measuring
//! vMix"): running the measurements' filtergraph of sources, and handing its
//! frames over on one clock.
//!
//! A sender's `--graph` is a filtergraph of sources alone, as the
//! measurements' FFmpeg runs them. Its output `[v]` is the video, in the
//! pixel format the sender takes, which every target gets, and `[a0]` on are
//! each target's audio, in planar float (`fltp`) at 48 kHz. libavfilter runs
//! it here, a frame at a time, on a thread of its own, ahead of the clock
//! ([`Graph::start`]), so that making a frame never holds up handing one
//! over. [`Graph::pace`] hands each frame over at the instant it's due, on
//! the sender's clock, its own, with its timestamp in 100 ns units from the
//! start, as libomt and Media Foundation take them.

use std::ffi::{CStr, CString};
use std::fs::File;
use std::io::{BufWriter, Write};
use std::path::Path;
use std::ptr;
use std::sync::Arc;
use std::sync::mpsc::{self, Receiver, SyncSender, sync_channel};
use std::thread::{self, JoinHandle};
use std::time::{Duration, Instant};

use ffmpeg_next::{self as ffmpeg, ffi, filter, format, frame};

/// The video's pixel format, which a sender gives [`Graph::start`].
pub use ffmpeg_next::format::Pixel;

pub type Error = Box<dyn std::error::Error>;

/// A frame of the graph's.
pub enum Frame {
    /// The video's, which goes to every target. In a packed format
    /// (`uyvy422`), `data` is `height` rows of `stride` bytes; in NV12, its
    /// two planes one after the other, packed tight (`stride` is `width`),
    /// as win-vcam takes them.
    Video { timestamp: i64, width: u32, height: u32, stride: usize, data: Arc<Vec<u8>> },
    /// One target's audio: `channels` planes of `samples` floats, one after
    /// the other.
    Audio { timestamp: i64, samples: usize, channels: usize, data: Vec<f32> },
}

impl Frame {
    /// When it's due, in 100 ns units from the start.
    pub fn timestamp(&self) -> i64 {
        match self {
            Frame::Video { timestamp, .. } | Frame::Audio { timestamp, .. } => *timestamp,
        }
    }
}

/// A frame and the target it goes to (`None` for the video, which goes to
/// every target).
pub type Made = (Frame, Option<usize>);

/// The graph, running on its thread.
pub struct Graph {
    /// The video's frame rate, as a fraction.
    pub rate: (i32, i32),
    frames: Receiver<Made>,
    producer: JoinHandle<Result<(), String>>,
}

impl Graph {
    /// Starts the graph `spec`, whose outputs are `[v]`, in `video`'s pixel
    /// format (`uyvy422` or `nv12`), and `[a0]` to `[a<audio - 1>]`, and
    /// returns once it's set up.
    pub fn start(spec: &str, video: format::Pixel, audio: usize) -> Result<Self, Error> {
        ffmpeg::init()?;
        let (ready, rate) = sync_channel(1);
        let (made, frames) = sync_channel(256);
        let spec = spec.to_owned();
        let producer = thread::spawn(move || produce(&spec, video, audio, ready, made));
        match rate.recv() {
            Ok(rate) => Ok(Self { rate, frames, producer }),
            Err(_) => {
                Err(producer.join().expect("the graph's thread panicked").expect_err("it ended before it began").into())
            }
        }
    }

    /// Hands each frame to `hand`, with the instant it did, when it's due on
    /// this thread's clock, counted from `start`, until the graph ends or a
    /// frame is due at `stop` or later. Every 5 s, gives `report` how late
    /// it handed frames over at most since the last time. Returns once the
    /// graph's thread has ended, with its error, if it had one.
    pub fn pace(
        self,
        start: Instant,
        stop: Option<Duration>,
        mut hand: impl FnMut(Frame, Option<usize>, Instant) -> Result<(), Error>,
        mut report: impl FnMut(Duration),
    ) -> Result<(), Error> {
        let mut late_max = Duration::ZERO;
        let mut last_report = Instant::now();
        for (frame, target) in self.frames {
            let due = Duration::from_nanos(frame.timestamp() as u64 * 100);
            if stop.is_some_and(|stop| due >= stop) {
                break;
            }
            let now = start.elapsed();
            if due > now {
                thread::sleep(due - now);
            } else {
                late_max = late_max.max(now - due);
            }
            hand(frame, target, Instant::now())?;
            if last_report.elapsed() >= Duration::from_secs(5) {
                last_report = Instant::now();
                report(late_max);
                late_max = Duration::ZERO;
            }
        }
        // The graph's thread ends once nothing takes its frames: the loop
        // above has dropped their receiver.
        Ok(self.producer.join().expect("the graph's thread panicked")?)
    }
}

/// One send, for a sender's `--sends`; its times are from the start.
pub struct Sent {
    pub video: bool,
    pub target: usize,
    pub timestamp: i64,
    pub handed: Duration,
    pub began: Duration,
    pub ended: Duration,
}

/// A log of sends, written on a thread of its own, so that no send waits
/// for the disk.
pub struct SendLog {
    writer: JoinHandle<std::io::Result<()>>,
}

impl SendLog {
    /// Starts logging to `path` the sends that come on the sender this
    /// returns beside it, as CSV: `v` or `a` for video or audio, the target
    /// (in the column `source`, which `read-sends.ps1` reads), the frame's
    /// timestamp, and when it was handed over, when its send began and when
    /// it ended, all in microseconds from the start.
    pub fn start(path: &Path) -> std::io::Result<(Self, mpsc::Sender<Sent>)> {
        let file = BufWriter::new(File::create(path)?);
        let (log, sends) = mpsc::channel();
        Ok((Self { writer: thread::spawn(move || write_sends(file, sends)) }, log))
    }

    /// Waits until every sender of sends has gone, and the log is written.
    pub fn finish(self) -> std::io::Result<()> {
        self.writer.join().expect("the log's thread panicked")
    }
}

/// Writes each send that comes on `sends` to `file`, flushing about every
/// second, until every sender of sends has gone.
fn write_sends(mut file: BufWriter<File>, sends: Receiver<Sent>) -> std::io::Result<()> {
    writeln!(file, "kind,source,timestamp_us,handed_us,began_us,ended_us")?;
    let mut flushed = Instant::now();
    for sent in sends {
        writeln!(
            file,
            "{},{},{},{},{},{}",
            if sent.video { 'v' } else { 'a' },
            sent.target,
            sent.timestamp / 10,
            sent.handed.as_micros(),
            sent.began.as_micros(),
            sent.ended.as_micros()
        )?;
        if flushed.elapsed() >= Duration::from_secs(1) {
            file.flush()?;
            flushed = Instant::now();
        }
    }
    file.flush()
}

/// Runs the graph `spec`, whose outputs are `[v]` and `[a0]` to
/// `[a<audio - 1>]`. Sends the video's frame rate on `ready` once the graph
/// is set up, then every frame on `made`, in the order of their timestamps,
/// until the graph ends or nothing takes them.
fn produce(
    spec: &str,
    video: format::Pixel,
    audio: usize,
    ready: SyncSender<(i32, i32)>,
    made: SyncSender<Made>,
) -> Result<(), String> {
    let run = || -> Result<(), Error> {
        let mut graph = filter::Graph::new();
        let outputs = parse_sources(&mut graph, spec)?;
        let expected: Vec<String> =
            std::iter::once("v".to_string()).chain((0..audio).map(|i| format!("a{i}"))).collect();
        let (mut found, mut wanted) = (outputs.clone(), expected.clone());
        found.sort();
        wanted.sort();
        if found != wanted {
            return Err(format!("the graph's outputs are {outputs:?}, not {expected:?}").into());
        }
        graph.validate()?;
        let rate = unsafe { ffi::av_buffersink_get_frame_rate(graph.get("v").expect("linked above").as_ptr()) };
        if ready.send((rate.num, rate.den)).is_err() {
            return Ok(());
        }
        // Each output's next frame, and whether it has ended.
        let mut next: Vec<Option<Made>> = expected.iter().map(|_| None).collect();
        let mut ended = vec![false; expected.len()];
        loop {
            for (k, label) in expected.iter().enumerate() {
                if next[k].is_none() && !ended[k] {
                    next[k] = pull(&mut graph, label, video)?;
                    ended[k] = next[k].is_none();
                }
            }
            let Some(k) = (0..next.len())
                .filter(|&k| next[k].is_some())
                .min_by_key(|&k| next[k].as_ref().expect("some").0.timestamp())
            else {
                return Ok(());
            };
            if made.send(next[k].take().expect("some")).is_err() {
                return Ok(());
            }
        }
    };
    run().map_err(|e| e.to_string())
}

/// Parses `spec`, a graph of sources, into `graph`, and ends each of its
/// outputs in a sink named for its label, which `pull` reads. Returns the
/// labels.
fn parse_sources(graph: &mut filter::Graph, spec: &str) -> Result<Vec<String>, Error> {
    let spec = CString::new(spec)?;
    let mut inputs = ptr::null_mut();
    let mut outputs = ptr::null_mut();
    let mut labels = Vec::new();
    unsafe {
        let result = ffi::avfilter_graph_parse2(graph.as_mut_ptr(), spec.as_ptr(), &mut inputs, &mut outputs);
        if result < 0 {
            return Err(ffmpeg::Error::from(result).into());
        }
        let open_input = !inputs.is_null();
        ffi::avfilter_inout_free(&mut inputs);
        if open_input {
            ffi::avfilter_inout_free(&mut outputs);
            return Err("the graph has an open input: it must make its frames itself".into());
        }
        let mut output = outputs;
        while !output.is_null() {
            let label = if (*output).name.is_null() {
                String::new()
            } else {
                CStr::from_ptr((*output).name).to_string_lossy().into_owned()
            };
            let pad = (*output).pad_idx as i32;
            let kind = ffi::avfilter_pad_get_type((*(*output).filter_ctx).output_pads, pad);
            let sink = match kind {
                ffi::AVMediaType::AVMEDIA_TYPE_VIDEO => "buffersink",
                ffi::AVMediaType::AVMEDIA_TYPE_AUDIO => "abuffersink",
                _ => {
                    ffi::avfilter_inout_free(&mut outputs);
                    return Err(format!("output {label:?} is neither video nor audio").into());
                }
            };
            let mut context = graph.add(&filter::find(sink).expect("libavfilter has its sinks"), &label, "")?;
            let linked = ffi::avfilter_link((*output).filter_ctx, pad as u32, context.as_mut_ptr(), 0);
            if linked < 0 {
                ffi::avfilter_inout_free(&mut outputs);
                return Err(ffmpeg::Error::from(linked).into());
            }
            labels.push(label);
            output = (*output).next;
        }
        ffi::avfilter_inout_free(&mut outputs);
    }
    Ok(labels)
}

/// The next frame of output `label`, with the target it goes to (`None`
/// for the video), or `None` once the output has ended. The video must be
/// in `pixel`'s format.
fn pull(graph: &mut filter::Graph, label: &str, pixel: format::Pixel) -> Result<Option<Made>, Error> {
    let mut context = graph.get(label).expect("a sink for every label");
    let base = unsafe { ffi::av_buffersink_get_time_base(context.as_ptr()) };
    let timestamp = |pts: Option<i64>| -> Result<i64, Error> {
        let pts = pts.ok_or_else(|| format!("a frame of {label} has no timestamp"))?;
        Ok((pts as i128 * 10_000_000 * base.num as i128 / base.den as i128) as i64)
    };
    if label == "v" {
        let mut video = frame::Video::empty();
        match context.sink().frame(&mut video) {
            Ok(()) => {}
            Err(ffmpeg::Error::Eof) => return Ok(None),
            Err(e) => return Err(e.into()),
        }
        if video.format() != pixel {
            return Err(format!("[v] is {:?}, not {pixel:?}", video.format()).into());
        }
        let (width, height) = (video.width(), video.height());
        let (stride, data) = match pixel {
            format::Pixel::NV12 => {
                let (w, h) = (width as usize, height as usize);
                let mut data = Vec::with_capacity(w * h * 3 / 2);
                // The luma's rows, then the chroma's, at half the height.
                for (plane, rows) in [(0, h), (1, h / 2)] {
                    let (stride, bytes) = (video.stride(plane), video.data(plane));
                    for row in 0..rows {
                        data.extend_from_slice(&bytes[row * stride..row * stride + w]);
                    }
                }
                (w, data)
            }
            _ => {
                let stride = video.stride(0);
                (stride, video.data(0)[..stride * height as usize].to_vec())
            }
        };
        let at = timestamp(video.pts())?;
        let data = Arc::new(data);
        return Ok(Some((Frame::Video { timestamp: at, width, height, stride, data }, None)));
    }
    let target: usize = label[1..].parse()?;
    let mut audio = frame::Audio::empty();
    match context.sink().frame(&mut audio) {
        Ok(()) => {}
        Err(ffmpeg::Error::Eof) => return Ok(None),
        Err(e) => return Err(e.into()),
    }
    if audio.format() != format::Sample::F32(format::sample::Type::Planar) || audio.rate() != 48000 {
        return Err(format!("[{label}] is {:?} at {} Hz, not fltp at 48000", audio.format(), audio.rate()).into());
    }
    let channels = audio.channels() as usize;
    let samples = audio.samples();
    let mut data = Vec::with_capacity(channels * samples);
    for channel in 0..channels {
        data.extend_from_slice(&audio.plane::<f32>(channel)[..samples]);
    }
    let at = timestamp(audio.pts())?;
    Ok(Some((Frame::Audio { timestamp: at, samples, channels, data }, Some(target))))
}
