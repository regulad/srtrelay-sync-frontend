//! Sends the same numbered frames to several OMT sources at the same
//! instant, each with audio of its own: the OMT counterpart of
//! `send-srt.ps1`, for measuring how far apart vMix keeps its OMT inputs'
//! frames and audio (AGENTS.md, "Measuring vMix").
//!
//! `--graph` is a filtergraph of sources alone, as the measurements' FFmpeg
//! runs them. Its output `[v]` is the video, in `uyvy422`, which every
//! source sends, and `[a0]` on are each source's audio, in planar float
//! (`fltp`). libavfilter runs it here, a frame at a time. This program paces
//! it on one clock, its own, and at the instant each frame is due hands it
//! to the thread of every source that sends it, with its timestamp in
//! 100 ns units from the start, as libomt takes them. libomt sends a frame
//! with a timestamp of its own at once, without pacing it (libomtnet's
//! `OMTClock.cs`), so the pacing is this program's alone.

use std::ffi::{CStr, CString, c_char};
use std::fs::File;
use std::io::{BufWriter, Write};
use std::path::PathBuf;
use std::ptr;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, SyncSender, sync_channel};
use std::thread;
use std::time::{Duration, Instant};

use clap::Parser;
use ffmpeg_next::{self as ffmpeg, ffi, filter, format, frame};

#[allow(non_camel_case_types, non_upper_case_globals, non_snake_case, dead_code)]
mod omt {
    include!(concat!(env!("OUT_DIR"), "/libomt.rs"));
}

type Error = Box<dyn std::error::Error>;

/// Sends numbered frames, and audio marks, to several OMT sources at once.
#[derive(Parser)]
struct Args {
    /// A filtergraph of sources, whose outputs are `[v]` and `[a0]` to
    /// `[a<count - 1>]`.
    #[arg(long)]
    graph: String,
    /// How many OMT sources.
    #[arg(long, default_value_t = 4)]
    count: usize,
    /// Each source's name, `{}` being its index; OMT calls it
    /// `HOSTNAME (name)`.
    #[arg(long, default_value = "interposer {}")]
    name: String,
    /// How long to send, in seconds; 0 sends until the program is stopped.
    #[arg(long, default_value_t = 0.0)]
    seconds: f64,
    /// Where libomt keeps its settings and logs (`OMT_STORAGE_PATH`),
    /// rather than `C:\ProgramData\OMT`.
    #[arg(long)]
    storage: Option<PathBuf>,
    /// A CSV file to write every send to, as it goes: `v` or `a` for video
    /// or audio, the source, the frame's timestamp, and when it was handed
    /// over, when its send began and when it ended, all in microseconds
    /// from the start.
    #[arg(long)]
    sends: Option<PathBuf>,
}

/// A frame for one source's thread to send.
enum Job {
    Video { timestamp: i64, data: Arc<Vec<u8>>, stride: i32 },
    Audio { timestamp: i64, samples: i32, channels: i32, data: Vec<f32> },
}

/// A libomt sender, which only its own thread sends with.
struct OmtSender(*mut omt::omt_send_t);
// SAFETY: libomt's senders aren't tied to the thread that made them; each
// is used by one thread at a time but for omt_send_connections, a query.
unsafe impl Send for OmtSender {}

/// One send, for `--sends`; its times are from the start.
struct Sent {
    video: bool,
    source: usize,
    timestamp: i64,
    handed: Duration,
    began: Duration,
    ended: Duration,
}

/// What a source's thread needs besides its frames.
struct Source {
    index: usize,
    sender: OmtSender,
    rate: (i32, i32),
    start: Instant,
    /// Its slowest send since the last report, in microseconds.
    slowest: Arc<AtomicU64>,
    log: Option<mpsc::Sender<Sent>>,
}

fn main() -> Result<(), Error> {
    let args = Args::parse();
    if let Some(storage) = &args.storage {
        std::fs::create_dir_all(storage)?;
        // SAFETY: no other thread runs yet, and libomt reads it at its
        // first call, below.
        unsafe { std::env::set_var("OMT_STORAGE_PATH", storage) };
    }
    ffmpeg::init()?;

    // The graph runs on a thread of its own, ahead of the clock, so that
    // making a frame never holds up sending one.
    let (ready, rate) = sync_channel(1);
    let (made, frames) = sync_channel(256);
    let (spec, count) = (args.graph.clone(), args.count);
    let producer = thread::spawn(move || produce(&spec, count, ready, made));
    let Ok((rate_n, rate_d)) = rate.recv() else {
        return Err(producer.join().expect("the graph's thread panicked").expect_err("it ended before it began").into());
    };

    // The sources.
    let mut sources = Vec::new();
    for i in 0..args.count {
        let name = CString::new(args.name.replace("{}", &i.to_string()))?;
        let sender = unsafe { omt::omt_send_create(name.as_ptr(), omt::OMTQuality_Default) };
        if sender.is_null() {
            return Err(format!("libomt made no sender named {name:?}").into());
        }
        // Its address, `HOSTNAME (name)`, which a receiver names it by;
        // send-omt.ps1 reads these lines.
        let mut address = [0 as c_char; 512];
        unsafe { omt::omt_send_getaddress(sender, address.as_mut_ptr(), address.len() as i32) };
        println!("source {i}: {}", unsafe { CStr::from_ptr(address.as_ptr()) }.to_string_lossy());
        sources.push(OmtSender(sender));
    }

    // The log of sends, written on a thread of its own, so that no send
    // waits for the disk.
    let (log, writer) = match &args.sends {
        Some(path) => {
            let file = BufWriter::new(File::create(path)?);
            let (log, sends) = mpsc::channel();
            (Some(log), Some(thread::spawn(move || write_sends(file, sends))))
        }
        None => (None, None),
    };

    // Each source's thread, which sends its frames. Its queue holds about a
    // second of frames: a source whose sends fall behind holds up only
    // itself.
    let start = Instant::now();
    let mut queues: Vec<SyncSender<(Job, Instant)>> = Vec::new();
    let mut threads = Vec::new();
    let mut slowest_sends: Vec<Arc<AtomicU64>> = Vec::new();
    for (index, sender) in sources.iter().enumerate() {
        let (queue, jobs) = sync_channel(256);
        let slowest = Arc::new(AtomicU64::new(0));
        slowest_sends.push(Arc::clone(&slowest));
        let source =
            Source { index, sender: OmtSender(sender.0), rate: (rate_n, rate_d), start, slowest, log: log.clone() };
        threads.push(thread::spawn(move || send_all(source, jobs)));
        queues.push(queue);
    }
    drop(log);

    // Each frame at its timestamp, on this thread's clock.
    let stop = (args.seconds > 0.0).then(|| Duration::from_secs_f64(args.seconds));
    let mut late_max = Duration::ZERO;
    let mut last_report = Instant::now();
    for (timestamp, job, source) in frames {
        let due = Duration::from_nanos(timestamp as u64 * 100);
        if stop.is_some_and(|stop| due >= stop) {
            break;
        }
        let now = start.elapsed();
        if due > now {
            thread::sleep(due - now);
        } else {
            late_max = late_max.max(now - due);
        }
        let handed = Instant::now();
        match (job, source) {
            (Job::Video { timestamp, data, stride }, None) => {
                for queue in &queues {
                    queue.send((Job::Video { timestamp, data: Arc::clone(&data), stride }, handed))?;
                }
            }
            (job, Some(i)) => queues[i].send((job, handed))?,
            (_, None) => unreachable!("only video goes to every source"),
        }
        if last_report.elapsed() >= Duration::from_secs(5) {
            last_report = Instant::now();
            let connections: Vec<i32> = sources.iter().map(|s| unsafe { omt::omt_send_connections(s.0) }).collect();
            let slowest: Vec<String> =
                slowest_sends.iter().map(|s| format!("{:.1}", s.swap(0, Ordering::Relaxed) as f64 / 1000.0)).collect();
            println!(
                "{:.0} s: connections {connections:?}, handed over up to {late_max:?} late, slowest sends {slowest:?} ms",
                start.elapsed().as_secs_f64()
            );
            late_max = Duration::ZERO;
        }
    }

    // The graph's thread ends once nothing takes its frames, and each
    // source's once its queue closes.
    let produced = producer.join().expect("the graph's thread panicked");
    drop(queues);
    for thread in threads {
        thread.join().expect("a source's thread panicked");
    }
    for source in sources {
        unsafe { omt::omt_send_destroy(source.0) };
    }
    unsafe { omt::omt_shutdown() };
    // The log's thread ends once every source's thread has.
    if let Some(writer) = writer {
        writer.join().expect("the log's thread panicked")?;
    }
    Ok(produced?)
}

/// Writes each send that comes on `sends` to `file`, as `--sends` says,
/// flushing about every second, until every source's thread has ended.
fn write_sends(mut file: BufWriter<File>, sends: mpsc::Receiver<Sent>) -> std::io::Result<()> {
    writeln!(file, "kind,source,timestamp_us,handed_us,began_us,ended_us")?;
    let mut flushed = Instant::now();
    for sent in sends {
        writeln!(
            file,
            "{},{},{},{},{},{}",
            if sent.video { 'v' } else { 'a' },
            sent.source,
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

/// A frame, its timestamp, and the source it goes to (`None` for the video,
/// which goes to every source).
type Made = (i64, Job, Option<usize>);

/// Runs the graph `spec`, whose outputs are `[v]` and `[a0]` to
/// `[a<count - 1>]`. Sends the video's frame rate on `ready` once the graph
/// is set up, then every frame on `made`, in the order of their timestamps,
/// until the graph ends or nothing takes them.
fn produce(spec: &str, count: usize, ready: SyncSender<(i32, i32)>, made: SyncSender<Made>) -> Result<(), String> {
    let run = || -> Result<(), Error> {
        let mut graph = filter::Graph::new();
        let outputs = parse_sources(&mut graph, spec)?;
        let expected: Vec<String> =
            std::iter::once("v".to_string()).chain((0..count).map(|i| format!("a{i}"))).collect();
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
                    next[k] = pull(&mut graph, label)?;
                    ended[k] = next[k].is_none();
                }
            }
            let Some(k) =
                (0..next.len()).filter(|&k| next[k].is_some()).min_by_key(|&k| next[k].as_ref().expect("some").0)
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

/// The next frame of output `label`, as a job and its timestamp, with the
/// source it goes to (`None` for the video, which goes to every source), or
/// `None` once the output has ended.
fn pull(graph: &mut filter::Graph, label: &str) -> Result<Option<Made>, Error> {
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
        if video.format() != format::Pixel::UYVY422 {
            return Err(format!("[v] is {:?}, not uyvy422", video.format()).into());
        }
        let stride = video.stride(0) as i32;
        let data = Arc::new(video.data(0)[..stride as usize * video.height() as usize].to_vec());
        let at = timestamp(video.pts())?;
        return Ok(Some((at, Job::Video { timestamp: at, data, stride }, None)));
    }
    let source: usize = label[1..].parse()?;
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
    Ok(Some((at, Job::Audio { timestamp: at, samples: samples as i32, channels: channels as i32, data }, Some(source))))
}

/// Sends each job that comes for `source`, with when it was handed over,
/// until the queue closes, and prints how long its sends took.
fn send_all(source: Source, jobs: Receiver<(Job, Instant)>) {
    let (mut slowest, mut total, mut sends) = (Duration::ZERO, Duration::ZERO, 0u32);
    for (job, handed) in jobs {
        // SAFETY: libomt asks for a zeroed frame; every field is an integer,
        // a float or a pointer.
        let mut frame: omt::OMTMediaFrame = unsafe { std::mem::zeroed() };
        let (_keep_video, _keep_audio);
        match job {
            Job::Video { timestamp, data, stride } => {
                frame.Type = omt::OMTFrameType_Video;
                frame.Timestamp = timestamp;
                frame.Codec = omt::OMTCodec_UYVY;
                frame.Width = stride / 2;
                frame.Height = data.len() as i32 / stride;
                frame.Stride = stride;
                (frame.FrameRateN, frame.FrameRateD) = source.rate;
                frame.AspectRatio = 16.0 / 9.0;
                frame.ColorSpace = omt::OMTColorSpace_BT709;
                frame.Data = data.as_ptr() as *mut _;
                frame.DataLength = data.len() as i32;
                _keep_video = Some(data);
                _keep_audio = None;
            }
            Job::Audio { timestamp, samples, channels, data } => {
                frame.Type = omt::OMTFrameType_Audio;
                frame.Timestamp = timestamp;
                frame.Codec = omt::OMTCodec_FPA1;
                frame.SampleRate = 48000;
                frame.Channels = channels;
                frame.SamplesPerChannel = samples;
                frame.Data = data.as_ptr() as *mut _;
                frame.DataLength = (data.len() * 4) as i32;
                _keep_video = None;
                _keep_audio = Some(data);
            }
        }
        let began = Instant::now();
        // SAFETY: the frame's data lives until the end of this iteration.
        unsafe { omt::omt_send(source.sender.0, &mut frame) };
        let ended = Instant::now();
        let took = ended - began;
        (slowest, total, sends) = (slowest.max(took), total + took, sends + 1);
        source.slowest.fetch_max(took.as_micros() as u64, Ordering::Relaxed);
        if let Some(log) = &source.log {
            // The log's thread ends only after this one.
            let _ = log.send(Sent {
                video: frame.Type == omt::OMTFrameType_Video,
                source: source.index,
                timestamp: frame.Timestamp,
                handed: handed - source.start,
                began: began - source.start,
                ended: ended - source.start,
            });
        }
    }
    println!(
        "source {} sent {sends} frames, each in {:?} on average, {slowest:?} at most",
        source.index,
        total / sends.max(1)
    );
}
