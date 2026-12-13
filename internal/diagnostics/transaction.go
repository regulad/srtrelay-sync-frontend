package diagnostics

import (
	"context"
	"sync"

	"github.com/getsentry/sentry-go"
)

// Status is how a transaction ended.
type Status = sentry.SpanStatus

// The statuses the frontend's transactions end with, as ChronoTV's: ok, canceled by the operator,
// refused for what the operator has to change first, and failed.
const (
	OK                 = sentry.SpanStatusOK
	Canceled           = sentry.SpanStatusCanceled
	FailedPrecondition = sentry.SpanStatusFailedPrecondition
	InternalError      = sentry.SpanStatusInternalError
)

// Transaction is one of the usage statistics: a transaction that Sentry gets once it ends, with
// the data set on it, as ChronoTV's are. While diagnostics are off, it's nothing.
type Transaction struct {
	mu   sync.Mutex
	span *sentry.Span
}

// Begin begins a transaction named name, of the operation operation.
func Begin(name, operation string) *Transaction {
	t := &Transaction{}
	if on.Load() {
		t.span = sentry.StartTransaction(context.Background(), name,
			sentry.WithOpName(operation), sentry.WithTransactionSource(sentry.SourceTask))
	}
	return t
}

// Set sets the transaction's datum key to value.
func (t *Transaction) Set(key string, value any) {
	if t == nil {
		return
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.span != nil {
		t.span.SetData(key, value)
	}
}

// End ends the transaction with status, if it hasn't ended, which sends it.
func (t *Transaction) End(status Status) {
	if t == nil {
		return
	}
	t.mu.Lock()
	defer t.mu.Unlock()
	if t.span != nil {
		t.span.Status = status
		t.span.Finish()
		t.span = nil
	}
}
