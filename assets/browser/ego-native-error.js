function nativeErrorObservation(error) {
      switch (error?.code) {
        case 'EGO_PAGE_DIALOG_OPENED': return {
          code: error.code, method: error.method,
          sessionId: error.sessionId, dialog: error.dialog
        };
        case 'EGO_PAGE_EVALUATION_TIMED_OUT': return {
          code: error.code, timeoutMs: error.timeoutMs,
          executionStopped: error.executionStopped,
          mayHaveLateEffects: error.mayHaveLateEffects,
          pageResponsive: error.pageResponsive
        };
        case 'EGO_NAVIGATION_TIMEOUT': return {
          code: error.code, timeoutMs: error.timeoutMs,
          committed: error.committed, waitUntil: error.waitUntil,
          ...(error.url === undefined ? {} : {url: error.url}),
          ...(error.readyState === undefined ? {} : {readyState: error.readyState})
        };
        default: return undefined;
      }
}
