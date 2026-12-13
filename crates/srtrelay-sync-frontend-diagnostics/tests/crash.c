// SPDX-License-Identifier: AGPL-3.0-or-later

/* For the tests (end_to_end.rs): a crash, and the handler above an entry
 * point, which for a custom action is Windows Installer's. Its object is in
 * the shim's library, and linked only where something calls it. */

#define WIN32_LEAN_AND_MEAN
#include <windows.h>

/* An access violation. */
void srtrelay_sync_frontend_diagnostics_test_crash(void)
{
	volatile int *volatile nowhere = NULL;

	*nowhere = 1;
}

/* Whether a crash in body(context) got here, past whatever filters body
 * runs under. */
int srtrelay_sync_frontend_diagnostics_test_crashes_above(void (*body)(void *), void *context)
{
	__try {
		body(context);
	} __except (EXCEPTION_EXECUTE_HANDLER) {
		return 1;
	}
	return 0;
}
