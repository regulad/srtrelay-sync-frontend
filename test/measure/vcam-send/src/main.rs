//! Sends the same numbered frames to several virtual cameras at the same
//! instant: the camera counterpart of `omt-send`, for measuring how far
//! apart vMix keeps its camera inputs' frames (AGENTS.md, "Measuring
//! vMix"). A camera carries no audio.
//!
//! It makes `--count` cameras of the interposer's media source
//! (`interposer_vcam::IDENTITY`, which `vcam.ps1` registers), each for as
//! long as it runs, of `--width` by `--height` at the graph's rate.
//! paced-graph runs `--graph`, whose `[v]` every camera shows, in NV12, and
//! paces its frames on one clock, this program's own: at the instant each
//! frame is due, this program hands it to every camera's thread, which
//! writes it to that camera's shared memory (win-vcam's `frames`). The
//! source makes that memory when an app first starts the camera, so until
//! then a camera's thread drops its frames, and tries every 250 ms to open
//! it.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, SyncSender, sync_channel};
use std::thread;
use std::time::{Duration, Instant};

use clap::Parser;
use paced_graph::{Error, Frame, Graph, Pixel, SendLog, Sent};
use win_vcam::frames::{Names, Writer};
use win_vcam::{Camera, Format, VirtualCamera};
use windows::Win32::System::SystemInformation::GetTickCount64;

/// Sends numbered frames to several virtual cameras at once.
#[derive(Parser)]
struct Args {
    /// A filtergraph of sources, whose one output is `[v]`, in NV12.
    #[arg(long)]
    graph: String,
    /// How many cameras.
    #[arg(long, default_value_t = 4)]
    count: usize,
    /// Each camera's name, `{}` being its index, as apps list it.
    /// DirectShow apps see ` (Windows Virtual Camera)` after it.
    #[arg(long, default_value = "interposer {}")]
    name: String,
    /// The cameras' width; a frame of another size is centered on black.
    #[arg(long, default_value_t = 1920)]
    width: u32,
    /// The cameras' height.
    #[arg(long, default_value_t = 1080)]
    height: u32,
    /// How long to send, in seconds; 0 sends until the program is stopped.
    #[arg(long, default_value_t = 0.0)]
    seconds: f64,
    /// A CSV file to write every write to a camera's memory to, as it goes
    /// (paced-graph's `SendLog`).
    #[arg(long)]
    sends: Option<PathBuf>,
}

/// What a camera's thread needs besides its frames, and what it reports.
struct Feed {
    index: usize,
    names: Names,
    start: Instant,
    /// Its slowest write since the last report, in microseconds.
    slowest: Arc<AtomicU64>,
    /// When its source last took a picture (`GetTickCount64`), 0 before
    /// the first.
    read_at: Arc<AtomicU64>,
    log: Option<mpsc::Sender<Sent>>,
}

fn main() -> Result<(), Error> {
    let args = Args::parse();
    let graph = Graph::start(&args.graph, Pixel::NV12, 0)?;
    let (numerator, denominator) = graph.rate;
    let format = Format { width: args.width, height: args.height, rate: (numerator as u32, denominator as u32) };
    format.check()?;

    // The cameras, which Windows removes as this program ends, however it
    // ends.
    let mut cameras = Vec::new();
    for i in 0..args.count {
        let name = args.name.replace("{}", &i.to_string());
        let id = format!("camera{i}");
        let camera =
            VirtualCamera::start(&interposer_vcam::IDENTITY, &Camera { name: &name, id: &id, format }, |_| Ok(()))
                .map_err(|e| format!("camera {i}: {e} (is the source registered? vcam.ps1)"))?;
        // send-vcam.ps1 reads these lines.
        println!("camera {i}: {name}");
        cameras.push(camera);
    }

    let (writer, log) = match &args.sends {
        Some(path) => {
            let (writer, log) = SendLog::start(path)?;
            (Some(writer), Some(log))
        }
        None => (None, None),
    };

    // Each camera's thread, which writes its frames. Its queue holds about a
    // second of frames: a camera whose writes fall behind holds up only
    // itself.
    let start = Instant::now();
    let mut queues: Vec<SyncSender<(Frame, Instant)>> = Vec::new();
    let mut threads = Vec::new();
    let mut slowest_writes = Vec::new();
    let mut reads = Vec::new();
    for (index, camera) in cameras.iter().enumerate() {
        let (queue, jobs) = sync_channel(256);
        let (slowest, read_at) = (Arc::new(AtomicU64::new(0)), Arc::new(AtomicU64::new(0)));
        slowest_writes.push(Arc::clone(&slowest));
        reads.push(Arc::clone(&read_at));
        let feed = Feed { index, names: camera.names().clone(), start, slowest, read_at, log: log.clone() };
        threads.push(thread::spawn(move || write_all(feed, jobs)));
        queues.push(queue);
    }
    drop(log);

    // Each frame at its timestamp, on this thread's clock.
    let stop = (args.seconds > 0.0).then(|| Duration::from_secs_f64(args.seconds));
    let produced = graph.pace(
        start,
        stop,
        |frame, _, handed| {
            if let Frame::Video { timestamp, width, height, stride, data } = frame {
                for queue in &queues {
                    let data = Arc::clone(&data);
                    queue.send((Frame::Video { timestamp, width, height, stride, data }, handed))?;
                }
            }
            Ok(())
        },
        |late_max| {
            let now = unsafe { GetTickCount64() };
            let read: Vec<String> = reads
                .iter()
                .map(|r| match r.load(Ordering::Relaxed) {
                    0 => "never".to_string(),
                    at => format!("{} ms ago", now.saturating_sub(at)),
                })
                .collect();
            let slowest: Vec<String> =
                slowest_writes.iter().map(|s| format!("{:.1}", s.swap(0, Ordering::Relaxed) as f64 / 1000.0)).collect();
            println!(
                "{:.0} s: read {read:?}, handed over up to {late_max:?} late, slowest writes {slowest:?} ms",
                start.elapsed().as_secs_f64()
            );
        },
    );

    // Each camera's thread ends once its queue closes.
    drop(queues);
    for thread in threads {
        thread.join().expect("a camera's thread panicked");
    }
    drop(cameras);
    // The log's thread ends once every camera's thread has.
    if let Some(writer) = writer {
        writer.finish()?;
    }
    produced
}

/// Writes each frame that comes for a camera, with when it was handed
/// over, until the queue closes, once its shared memory exists, and prints
/// how long its writes took.
fn write_all(feed: Feed, jobs: Receiver<(Frame, Instant)>) {
    let mut writer: Option<Writer> = None;
    let mut tried: Option<Instant> = None;
    let mut failed = String::new();
    let (mut slowest, mut total, mut writes, mut dropped) = (Duration::ZERO, Duration::ZERO, 0u32, 0u32);
    for (frame, handed) in jobs {
        let Frame::Video { timestamp, width, height, data, .. } = frame else {
            continue;
        };
        if writer.is_none() && tried.is_none_or(|t| t.elapsed() >= Duration::from_millis(250)) {
            tried = Some(Instant::now());
            match Writer::open(&feed.names) {
                Ok(Some(opened)) => {
                    println!(
                        "camera {}: an app started it, {:.3} s in",
                        feed.index,
                        feed.start.elapsed().as_secs_f64()
                    );
                    writer = Some(opened);
                }
                Ok(None) => {}
                // Each new error once, not every 250 ms.
                Err(e) if e != failed => {
                    eprintln!("camera {}: {e}", feed.index);
                    failed = e;
                }
                Err(_) => {}
            }
        }
        let Some(writer) = writer.as_mut() else {
            dropped += 1;
            continue;
        };
        let began = Instant::now();
        writer.write(width, height, &data);
        let ended = Instant::now();
        let took = ended - began;
        (slowest, total, writes) = (slowest.max(took), total + took, writes + 1);
        feed.slowest.fetch_max(took.as_micros() as u64, Ordering::Relaxed);
        if let Some(at) = writer.read_at() {
            feed.read_at.store(at, Ordering::Relaxed);
        }
        if let Some(log) = &feed.log {
            // The log's thread ends only after this one.
            let _ = log.send(Sent {
                video: true,
                target: feed.index,
                timestamp,
                handed: handed - feed.start,
                began: began - feed.start,
                ended: ended - feed.start,
            });
        }
    }
    println!(
        "camera {} wrote {writes} frames, each in {:?} on average, {slowest:?} at most, and dropped {dropped} before an app started it",
        feed.index,
        total / writes.max(1)
    );
}
