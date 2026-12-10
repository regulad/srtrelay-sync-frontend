//! Sends the same numbered frames to several OMT sources at the same
//! instant, each with audio of its own: the OMT counterpart of
//! `send-srt.ps1`, for measuring how far apart vMix keeps its OMT inputs'
//! frames and audio (AGENTS.md, "Measuring vMix").
//!
//! paced-graph runs `--graph`, whose `[v]` every source sends, in
//! `uyvy422`, and whose `[a0]` on are each source's audio. It paces the
//! frames on one clock, this program's own, and at the instant each frame is
//! due, this program hands it to the thread of every source that sends it,
//! with its timestamp in 100 ns units from the start, as libomt takes them.
//! libomt sends a frame with a timestamp of its own at once, without pacing
//! it (libomtnet's `OMTClock.cs`), so the pacing is this program's alone.

use std::ffi::{CStr, CString, c_char};
use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, SyncSender, sync_channel};
use std::thread;
use std::time::{Duration, Instant};

use clap::Parser;
use paced_graph::{Error, Frame, Graph, Pixel, SendLog, Sent};

#[allow(non_camel_case_types, non_upper_case_globals, non_snake_case, dead_code)]
mod omt {
    include!(concat!(env!("OUT_DIR"), "/libomt.rs"));
}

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
    /// A CSV file to write every send to, as it goes (paced-graph's
    /// `SendLog`).
    #[arg(long)]
    sends: Option<PathBuf>,
}

/// A libomt sender, which only its own thread sends with.
struct OmtSender(*mut omt::omt_send_t);
// SAFETY: libomt's senders aren't tied to the thread that made them; each
// is used by one thread at a time but for omt_send_connections, a query.
unsafe impl Send for OmtSender {}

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
    let graph = Graph::start(&args.graph, Pixel::UYVY422, args.count)?;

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

    let (writer, log) = match &args.sends {
        Some(path) => {
            let (writer, log) = SendLog::start(path)?;
            (Some(writer), Some(log))
        }
        None => (None, None),
    };

    // Each source's thread, which sends its frames. Its queue holds about a
    // second of frames: a source whose sends fall behind holds up only
    // itself.
    let start = Instant::now();
    let mut queues: Vec<SyncSender<(Frame, Instant)>> = Vec::new();
    let mut threads = Vec::new();
    let mut slowest_sends: Vec<Arc<AtomicU64>> = Vec::new();
    for (index, sender) in sources.iter().enumerate() {
        let (queue, jobs) = sync_channel(256);
        let slowest = Arc::new(AtomicU64::new(0));
        slowest_sends.push(Arc::clone(&slowest));
        let source = Source { index, sender: OmtSender(sender.0), rate: graph.rate, start, slowest, log: log.clone() };
        threads.push(thread::spawn(move || send_all(source, jobs)));
        queues.push(queue);
    }
    drop(log);

    // Each frame at its timestamp, on this thread's clock.
    let stop = (args.seconds > 0.0).then(|| Duration::from_secs_f64(args.seconds));
    let produced = graph.pace(
        start,
        stop,
        |frame, source, handed| {
            match (frame, source) {
                (Frame::Video { timestamp, width, height, stride, data }, None) => {
                    for queue in &queues {
                        let data = Arc::clone(&data);
                        queue.send((Frame::Video { timestamp, width, height, stride, data }, handed))?;
                    }
                }
                (frame, Some(i)) => queues[i].send((frame, handed))?,
                (_, None) => unreachable!("only video goes to every source"),
            }
            Ok(())
        },
        |late_max| {
            let connections: Vec<i32> = sources.iter().map(|s| unsafe { omt::omt_send_connections(s.0) }).collect();
            let slowest: Vec<String> =
                slowest_sends.iter().map(|s| format!("{:.1}", s.swap(0, Ordering::Relaxed) as f64 / 1000.0)).collect();
            println!(
                "{:.0} s: connections {connections:?}, handed over up to {late_max:?} late, slowest sends {slowest:?} ms",
                start.elapsed().as_secs_f64()
            );
        },
    );

    // Each source's thread ends once its queue closes.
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
        writer.finish()?;
    }
    produced
}

/// Sends each frame that comes for `source`, with when it was handed over,
/// until the queue closes, and prints how long its sends took.
fn send_all(source: Source, jobs: Receiver<(Frame, Instant)>) {
    let (mut slowest, mut total, mut sends) = (Duration::ZERO, Duration::ZERO, 0u32);
    for (job, handed) in jobs {
        // SAFETY: libomt asks for a zeroed frame; every field is an integer,
        // a float or a pointer.
        let mut frame: omt::OMTMediaFrame = unsafe { std::mem::zeroed() };
        let (_keep_video, _keep_audio);
        match job {
            Frame::Video { timestamp, width, height, stride, data } => {
                frame.Type = omt::OMTFrameType_Video;
                frame.Timestamp = timestamp;
                frame.Codec = omt::OMTCodec_UYVY;
                frame.Width = width as i32;
                frame.Height = height as i32;
                frame.Stride = stride as i32;
                (frame.FrameRateN, frame.FrameRateD) = source.rate;
                frame.AspectRatio = 16.0 / 9.0;
                frame.ColorSpace = omt::OMTColorSpace_BT709;
                frame.Data = data.as_ptr() as *mut _;
                frame.DataLength = data.len() as i32;
                _keep_video = Some(data);
                _keep_audio = None;
            }
            Frame::Audio { timestamp, samples, channels, data } => {
                frame.Type = omt::OMTFrameType_Audio;
                frame.Timestamp = timestamp;
                frame.Codec = omt::OMTCodec_FPA1;
                frame.SampleRate = 48000;
                frame.Channels = channels as i32;
                frame.SamplesPerChannel = samples as i32;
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
                target: source.index,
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
