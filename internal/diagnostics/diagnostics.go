// Package diagnostics reports the frontend's crashes, errors and usage to Sentry, through
// sentry-go, as ChronoTV's plugin reports its own through sentry-native (AGENTS.md,
// "Diagnostics"). PRIVACY.md says what's sent, and a change to what's sent changes it.
//
//   - Only a release's build sends anything, or a trial's: it has the DSN built in (dsns), and
//     any other build has none.
//   - Off when the environment has DO_NOT_TRACK set to anything but empty, 0 or false, as the
//     installer's custom actions are.
//   - Nothing that tells anyone apart: the same user, anonymous, on every computer, as ChronoTV's,
//     and no computer name, which sentry-go adds by itself (scrub).
//   - A crash, which Go writes to crash.txt in the frontend's folder (crash.go), goes at the next
//     start, and a panic on a goroutine of the frontend's own stops there (Recover).
//   - The frontend's own errors are errors, and the rest of what it logs breadcrumbs (Handler).
//   - Usage statistics are transactions (Begin). sentry-go has no sessions, which ChronoTV's
//     plugin sends one of for each run of OBS, so the frontend sends a transaction for each run
//     in their place. This is a workaround for https://github.com/getsentry/sentry-go/issues/360.
package diagnostics

import (
	"log/slog"
	"math"
	"os"
	"runtime/debug"
	"strconv"
	"strings"
	"sync/atomic"
	"time"
	"unsafe"

	"github.com/getsentry/sentry-go"
	"golang.org/x/sys/windows"
	"golang.org/x/sys/windows/registry"
)

// project is the DSN of the frontend's Sentry project, regulad/srtrelay-sync-frontend (platform
// Go, from regulad/homelab's tofu/sentry). A DSN only lets a client send events, so it isn't a
// secret.
const project = "https://153f1772c0e011f202a251f90e9c9562@o4506961510596608.ingest.us.sentry.io/4512596931969025"

// dsns is 1 where the build has the DSN built in, as ChronoTV's CHRONOTV_DSNS is: a tag's build
// on GitHub, or a trial's, which the installer's builder gives it to with -X (frontend_ldflags).
// Any other build has none, and sends nothing.
var dsns string

// environment is production for a tag's build on GitHub, which the installer's builder gives it
// to with -X as it gives dsns, and development for any other.
var environment = "development"

// dsn is the DSN this build sends to: project where it's built in, and none otherwise.
func dsn() string {
	if dsns == "1" {
		return project
	}
	return ""
}

// product names the release, as the installer's custom actions name theirs.
const product = "srtrelay-sync-frontend"

// module is the frontend's module path, whose code is the frontend's own.
const module = "github.com/regulad/srtrelay-sync-frontend"

// self is this package's prefix in a function's name: its own code reports nothing of itself.
const self = module + "/internal/diagnostics."

// flushTimeout is how long Stop waits for what's left to send.
const flushTimeout = 2 * time.Second

// on is whether diagnostics started, and so whether anything is sent.
var on atomic.Bool

// Options is what Start takes.
type Options struct {
	// Version is the frontend's, from its version resource.
	Version string
	// Dir is the frontend's folder, where Go's crash output goes.
	Dir string
}

// Start has Go write a crash to crash.txt in o.Dir, keeping the last run's as crash.old.txt,
// and starts Sentry's SDK, unless the build has no DSN or DO_NOT_TRACK says not to. It then
// reports the last run's crash, if it crashed, and returns whether it did.
func Start(o Options) bool {
	last := setCrashOutput(o.Dir)
	switch {
	case dsn() == "":
		slog.Info("this build of the frontend isn't a release, so it sends no diagnostics")
		return last != nil
	case DoNotTrack(os.Getenv("DO_NOT_TRACK")):
		slog.Info("DO_NOT_TRACK is set, so the frontend sends no diagnostics")
		return last != nil
	}
	options := clientOptions(Release(o.Version))
	if err := begin(options); err != nil {
		slog.Warn("Sentry's SDK wouldn't start, so the frontend sends no diagnostics", "error", err)
		return last != nil
	}
	slog.Info("diagnostics are on", "release", options.Release, "environment", options.Environment)
	if last != nil {
		sentry.CaptureEvent(last.event())
	}
	return last != nil
}

// clientOptions are the SDK's options, naming release.
func clientOptions(release string) sentry.ClientOptions {
	return sentry.ClientOptions{
		Dsn:         dsn(),
		Release:     release,
		Environment: environment,
		// The usage statistics are transactions, and every one of them is sent.
		EnableTracing:         true,
		TracesSampleRate:      1,
		AttachStacktrace:      true,
		BeforeSend:            scrub,
		BeforeSendTransaction: scrub,
	}
}

// begin starts the SDK with options, and sets what goes with everything it sends.
func begin(options sentry.ClientOptions) error {
	if err := sentry.Init(options); err != nil {
		return err
	}
	sentry.ConfigureScope(func(scope *sentry.Scope) {
		scope.SetUser(sentry.User{ID: "anonymous"})
		scope.SetContext("system", system())
	})
	on.Store(true)
	return nil
}

// Stop sends what's left to send, waiting up to flushTimeout.
func Stop() {
	if on.Load() {
		sentry.Flush(flushTimeout)
	}
}

// DoNotTrack reports whether a DO_NOT_TRACK of value asks for no tracking: set to anything but
// empty, 0 or false, as do_not_track in crates/srtrelay-sync-frontend-diagnostics has it.
func DoNotTrack(value string) bool {
	value = strings.Trim(value, " \t\r\n")
	return !(value == "" || value == "0" || strings.EqualFold(value, "false"))
}

// Release names the release, as the installer's custom actions name theirs (release() in the
// installer's builder): srtrelay-sync-frontend@<version>, with +<commit> for any build but a
// release's, the commit's first 12 characters, as Go's build recorded it.
func Release(version string) string {
	release := product + "@" + version
	if environment == "production" {
		return release
	}
	if info, ok := debug.ReadBuildInfo(); ok {
		for _, s := range info.Settings {
			if s.Key == "vcs.revision" && len(s.Value) >= 12 {
				return release + "+" + s.Value[:12]
			}
		}
	}
	return release
}

// Tag sets a tag on everything sent from now on.
func Tag(key, value string) {
	if on.Load() {
		sentry.ConfigureScope(func(scope *sentry.Scope) { scope.SetTag(key, value) })
	}
}

// scrub takes out of an event what sentry-go adds that would tell the computer apart: its name,
// which it gives as the event's server_name wherever the options set none (prepareEvent in its
// client.go). It also marks only the frontend's own frames as in-app: sentry-go marks every
// frame outside GOROOT, which a build with -trimpath has none of.
func scrub(event *sentry.Event, _ *sentry.EventHint) *sentry.Event {
	event.ServerName = ""
	for i := range event.Exception {
		if st := event.Exception[i].Stacktrace; st != nil {
			markInApp(st.Frames)
		}
	}
	for i := range event.Threads {
		if st := event.Threads[i].Stacktrace; st != nil {
			markInApp(st.Frames)
		}
	}
	return event
}

func markInApp(frames []sentry.Frame) {
	for i := range frames {
		frames[i].InApp = ours(frames[i].Module + ".")
	}
}

// ours reports whether the function named name, as the runtime names it, is the frontend's own
// code: its main package's or its module's, but this package's.
func ours(name string) bool {
	return strings.HasPrefix(name, "main.") ||
		strings.HasPrefix(name, module+"/") && !strings.HasPrefix(name, self)
}

// The registry keys system reads.
const (
	versionKey   = `SOFTWARE\Microsoft\Windows NT\CurrentVersion`
	processorKey = `HARDWARE\DESCRIPTION\System\CentralProcessor\0`
)

// system is the system context, as ChronoTV's diagnostics give it (set_context() in its
// crates/chronotv-diagnostics/src/system.rs): Windows' version and build, the processor, its
// threads, the memory in GiB, and the architecture.
func system() sentry.Context {
	c := sentry.Context{
		"cpu_threads": int(windows.GetActiveProcessorCount(windows.ALL_PROCESSOR_GROUPS)),
		"arch":        "x86_64",
	}
	if k, err := registry.OpenKey(registry.LOCAL_MACHINE, versionKey, registry.QUERY_VALUE); err == nil {
		if version, _, err := k.GetStringValue("DisplayVersion"); err == nil {
			c["windows_version"] = version
		}
		if build, _, err := k.GetStringValue("CurrentBuild"); err == nil {
			if revision, _, err := k.GetIntegerValue("UBR"); err == nil {
				build += "." + strconv.FormatUint(revision, 10)
			}
			c["windows_build"] = build
		}
		k.Close()
	}
	if k, err := registry.OpenKey(registry.LOCAL_MACHINE, processorKey, registry.QUERY_VALUE); err == nil {
		if cpu, _, err := k.GetStringValue("ProcessorNameString"); err == nil {
			c["cpu"] = strings.Trim(cpu, " ")
		}
		k.Close()
	}
	if gib, ok := memoryGiB(); ok {
		c["memory_gib"] = gib
	}
	return c
}

// memoryStatusEx is Windows' MEMORYSTATUSEX, which golang.org/x/sys/windows doesn't define.
type memoryStatusEx struct {
	length, memoryLoad                        uint32
	totalPhys, availPhys                      uint64
	totalPageFile, availPageFile              uint64
	totalVirtual, availVirtual, availExtended uint64
}

var globalMemoryStatusEx = windows.NewLazySystemDLL("kernel32.dll").NewProc("GlobalMemoryStatusEx")

// memoryGiB is the memory installed, in GiB, rounded, as ChronoTV's memory_gib() has it.
func memoryGiB() (float64, bool) {
	m := memoryStatusEx{length: uint32(unsafe.Sizeof(memoryStatusEx{}))}
	if r, _, _ := globalMemoryStatusEx.Call(uintptr(unsafe.Pointer(&m))); r == 0 {
		return 0, false
	}
	return math.Round(float64(m.totalPhys) / (1 << 30)), true
}
