async function nativeWorkflow(page, args, task, watchPage) {
  const completed = [];
  let pages = null, pendingAction = null;
  const hasPopup = args.steps.some(step => step.method === 'clickAndWaitForPopup');
  const hasRawTyping = args.steps.some(step => step.method === 'keyboard.type');
  // The lightweight event/task.page handle can lack targetId/openedBy. Only
  // the unique native inventory row supplies the canonical enriched Page.
  const canonicalPage = async observed => {
    if (!task || observed?.spaceId !== task.spaceId
        || typeof observed.label !== 'string' || observed.label.trim() === '')
      throw new Error('popup Page is not a managed handle in the bound Space');
    const matches = (await task.tabs()).filter(row => row.label === observed.label);
    if (matches.length !== 1) throw new Error('native Page label is absent or ambiguous');
    const row = matches[0], canonical = row.page;
    if (typeof row.targetId !== 'string' || row.targetId.trim() === ''
        || !['agent','unknown'].includes(row.openedBy)
        || !canonical || canonical.spaceId !== task.spaceId
        || canonical.label !== observed.label || canonical.targetId !== row.targetId
        || canonical.openedBy !== row.openedBy
        || (observed.targetId !== undefined && observed.targetId !== row.targetId)
        || (observed.openedBy !== undefined && observed.openedBy !== row.openedBy))
      throw new Error('native Page inventory identity disagrees with the observed handle');
    return {page:canonical, identity:{spaceId:task.spaceId,label:row.label,
      targetId:row.targetId,openedBy:row.openedBy}};
  };
  // Fixed host data comes from the same field lists as the OCaml receipt parser.
  // It is validation data, never evidence of release by itself.
  const cleanReceipt = answer => {
    const contract = args.inputReceiptContract;
    if (answer === null || typeof answer !== 'object' || Array.isArray(answer)
        || typeof answer.toJSON === 'function' || !contract) return false;
    if (!Object.keys(answer).every(key => contract.declaredMembers.includes(key))
        || Object.hasOwn(answer, 'dialog')) return false;
    if (!Object.hasOwn(answer, 'popups')) return true;
    return Array.isArray(answer.popups) && answer.popups.every(popup =>
      popup !== null && typeof popup === 'object' && !Array.isArray(popup)
      && typeof popup.toJSON !== 'function'
      && Object.keys(popup).every(key => contract.popupMembers.includes(key))
      && contract.requiredPopupStringMembers.every(key =>
        Object.hasOwn(popup, key) && typeof popup[key] === 'string' && popup[key] !== ''));
  };
  // These strings are evaluated only by the SDK's browser Page channel.
  // Never eval, import, or compile a caller's source in this Node process.
  const pageExpression = step => step.argumentJson === undefined ? step.source
    : '(' + step.source + ')(JSON.parse(' + JSON.stringify(step.argumentJson) + '))';
  // The part of the viewport a screenshot step asks for, or null for all of it
  // as it is. The SDK's clip is in document pixels and brings its own scale.
  // Past the viewport nothing is drawn, so a region is cut at its edges.
  const visiblePart = async (page, {region, zoom}) => {
    if (region === undefined && zoom === undefined) return null;
    const frame = await page.evaluate('({x: window.scrollX, y: window.scrollY,'
      + ' width: window.innerWidth, height: window.innerHeight, ratio: window.devicePixelRatio})');
    const x = region?.x ?? 0, y = region?.y ?? 0;
    const width = Math.min(region?.width ?? Infinity, frame.width - x);
    const height = Math.min(region?.height ?? Infinity, frame.height - y);
    if (!(width > 0 && height > 0))
      throw new Error('the region is outside the ' + frame.width + 'x' + frame.height + ' viewport');
    return {region: {x, y, width, height},
      clip: {x: frame.x + x, y: frame.y + y, width, height, scale: (zoom ?? 1) / frame.ratio}};
  };
  let effectStarted = false, completedEffect = false;
  let inputReleased = true;
  const thrownError = error => ({
    name: typeof error?.name === 'string' ? error.name : null,
    kind: typeof error?.kind === 'string' ? error.kind : null
  });
  const failure = (index, method, error, extra = {}) => {
    const nativeError = method === 'popupWait' ? undefined : nativeErrorObservation(error);
    return {
      completed, effectStarted, completedEffect, inputReleased,
      ...(pages === null ? {} : {pages}),
      ...(pendingAction === null ? {} : {pendingAction}),
      failure: {index, method, message: hasRawTyping
        ? 'native workflow stopped; inspect progress before continuing; never replay uncertain input'
        : String(error?.message ?? error),
        ...(nativeError === undefined ? {} : {nativeError}),
        ...(method !== 'popupWait' ? {} : {eventError:{
          ...(typeof error?.name === 'string' ? {name:error.name} : {}),
          ...(typeof error?.code === 'string' ? {code:error.code} : {}),
          ...(typeof error?.timeoutMs === 'number' && Number.isFinite(error.timeoutMs) && error.timeoutMs >= 0
            ? {timeoutMs:error.timeoutMs} : {})}}), ...extra}
    };
  };
  let initialUrl;
  try { initialUrl = await page.url(); }
  catch (error) { return failure(0, 'initialUrl', error); }
  if (initialUrl !== args.expectedUrl)
    return failure(0, 'initialUrl', 'the tab is at ' + initialUrl + ', not at expectedUrl; read it again');
  if (hasPopup || hasRawTyping) {
    try {
      if (hasRawTyping && (!args.nativeInputWindows || typeof nativeTypeWindow !== 'function'))
        throw new Error('raw typing requires its fixed Host-owned native window context');
      if (hasPopup && typeof watchPage !== 'function') throw new Error('popup workflow requires its fixed managed-Page download observer');
      const original = await canonicalPage(page), expected = args.expectedSourcePage;
      if (!expected || ['spaceId','label','targetId','openedBy'].some(key => original.identity[key] !== expected[key]))
        throw new Error('native source Page changed since the host inventory observation');
      page = original.page;
      pages = {source:original.identity,current:original.identity,transitions:[]};
    } catch (error) { return failure(0, 'pageIdentity', error); }
  }
  for (let index = 0; index < args.steps.length; index++) {
    const step = args.steps[index];
    const options = step.options ?? {};
    const pointerOptions = {...options, label: args.cursor + (options.label ? ' · ' + options.label : '')};
    let receipt = null, nativeInputWindow = null, nativeInputError, effect = false, pageResult = false, holdingInput = false;
    let aimed = null, landed = null;
    try {
      switch (step.method) {
        case 'clickAndWaitForPopup': {
          // Always consume the SDK waiter, including trigger failure. There is
          // no documented cancellation API and no host timeout/race is added.
          let waiter;
          try {
            waiter = page.waitForEvent('popup', step.popupOptions);
          } catch (error) { return failure(index, 'popupPreflight', error); }
          const event = Promise.resolve(waiter).then(
            popup => ({ok:true,popup}), error => ({ok:false,error}));
          let triggerError;
          holdingInput = effect = effectStarted = true; inputReleased = false;
          try {
            receipt = await page.click(step.selector, pointerOptions);
            pendingAction = {index,method:step.method,receipt:receipt ?? null};
            completedEffect = true;
            inputReleased = cleanReceipt(receipt);
          } catch (error) { triggerError = error; }
          const observed = await event;
          let acquired, identityError;
          if (observed.ok) {
            try {
              acquired = await canonicalPage(observed.popup);
              pages.transitions.push({index,source:pages.current,popup:acquired.identity,selected:false});
            } catch (error) { identityError = error; }
          }
          if (triggerError) return failure(index, step.method, triggerError, {thrown: thrownError(triggerError)});
          if (!inputReleased) return failure(index, step.method,
            'the popup trigger did not confirm input release; never replay it',
            receipt?.dialog ? {dialog:receipt.dialog} : {});
          if (!observed.ok) return failure(index, 'popupWait', observed.error);
          if (identityError) return failure(index, 'popupIdentity', identityError);
          watchPage(acquired.page, acquired.identity.label);
          pages.transitions[pages.transitions.length - 1].selected = true;
          pages.current = acquired.identity; page = acquired.page;
          pendingAction = null;
          break;
        }
        case 'click':
          // The SDK confirms the press on what the selector found, not that
          // this was the element the caller meant.
          aimed = await mascAim(page, args.watch, {});
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.click(step.selector, pointerOptions); break;
        case 'dblclick':
          aimed = await mascAim(page, args.watch, {});
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.dblclick(step.selector, pointerOptions); break;
        case 'hover': effect = effectStarted = true; receipt = await page.hover(step.selector, pointerOptions); break;
        case 'dragAndDrop':
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.dragAndDrop(step.selector, step.destination, pointerOptions);
          break;
        case 'mouse.click':
          // The SDK confirms the press at a point, not what was there. The
          // viewport the caller saw can refuse the press; the rest is evidence.
          try { aimed = await mascAim(page, args.watch, step); }
          catch (error) { return failure(index, 'viewportPreflight', error); }
          if (aimed.moved !== undefined) return failure(index, 'viewportPreflight', aimed.moved);
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.mouse.click(step.x, step.y, pointerOptions); break;
        case 'mouse.move': effect = effectStarted = true; receipt = await page.mouse.move(step.x, step.y, pointerOptions); break;
        case 'mouse.wheel': effect = effectStarted = true; receipt = await page.mouse.wheel(step.x, step.y, pointerOptions); break;
        case 'fill': effect = effectStarted = true; receipt = await page.fill(step.selector, step.text, options); break;
        case 'press':
          // This SDK selector wait is read-only. Failure is before this press;
          // a failure of the later press itself remains uncertain.
          try {
            await page.waitForSelector(step.selector, {
              state: 'attached', ...(options.timeout === undefined ? {} : {timeout: options.timeout})
            });
          } catch (error) { return failure(index, 'inputPreflight', error); }
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.press(step.selector, step.key, options); break;
        case 'focus': effect = effectStarted = true; receipt = await page.focus(step.selector, options); break;
        case 'reload': effect = effectStarted = true; receipt = await page.reload(options); break;
        case 'keyboard.type': {
          // One shared fixed producer verifies the native tail before this
          // loop can dispatch another step. The Host verifies it again.
          // Native setup can enable instrumentation or consume events even
          // when the raw holding call is subsequently proven not entered.
          effectStarted = true;
          const observed = await nativeTypeWindow(task, page, args.nativeInputWindows,
            index, step.text, step.options, pages.source, pages.current);
          if (observed.capture.entered) {
            effect = effectStarted = true; inputReleased = false;
          }
          if (observed.status !== 'completed') return failure(index, 'nativeTyping',
            observed.error ?? 'native typing completion is unconfirmed; never replay this step',
            {nativeInputWindow:observed.capture});
          nativeInputWindow = observed.capture; nativeInputError = observed.error;
          inputReleased = true;
          break;
        }
        case 'keyboard.insertText': effect = effectStarted = true; receipt = await page.keyboard.insertText(step.text); break;
        case 'keyboard.paste':
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.keyboard.paste(step.html === undefined ? step.text : {text: step.text, html: step.html});
          break;
        case 'keyboard.press':
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.keyboard.press(step.key, options); break;
        case 'selectOption': {
          const selection = JSON.parse(step.selectionJson);
          effect = effectStarted = true;
          receipt = await page.selectOption(step.selector, selection, options); break;
        }
        case 'goto': effect = effectStarted = true; receipt = await page.goto(step.url, options); break;
        case 'waitForURL': {
          const matcher = step.urlRegex === undefined ? step.url
            : new RegExp(step.urlRegex.source, step.urlRegex.flags);
          await page.waitForURL(matcher, options); break;
        }
        case 'waitForSelector': await page.waitForSelector(step.selector, {...options, state: step.state}); break;
        case 'waitForLoadState': await page.waitForLoadState(step.state, options); break;
        case 'evaluate': {
          const expression = pageExpression(step);
          effect = effectStarted = pageResult = true;
          receipt = await page.evaluate(expression); break;
        }
        case 'waitForFunction': {
          const expression = pageExpression(step);
          effect = effectStarted = pageResult = true;
          receipt = await page.waitForFunction(expression, undefined, options); break;
        }
        case 'fetch': {
          effect = effectStarted = pageResult = true;
          if (options.saveAs === undefined) {
            receipt = await page.fetch(step.url, options); break;
          }
          // saveAs is a requested artifact filename, never a host pathname.
          // The native SDK writes the bytes; the existing download reader
          // verifies and brokers only a positively completed save.
          const id = crypto.randomUUID();
          const path = args.downloads + '/' + id;
          const registry = globalThis.mascDownloads ??= {
            since: new Date().toISOString(), rows: [], watched: new Set()
          };
          const row = {id, label: pages === null ? args.label : pages.current.label, openers: [], source: 'fetch', url: step.url,
            suggestedFilename: options.saveAs, state: 'pending', path: null, reason: null};
          registry.rows.push(row);
          try {
            const saved = await page.fetch(step.url, {...options, saveAs: path});
            const fields = ['ok', 'status', 'statusText', 'url', 'headers', 'savedPath'];
            if (saved === null || typeof saved !== 'object' || Array.isArray(saved)
                || Object.keys(saved).length !== fields.length
                || !fields.every(key => Object.hasOwn(saved, key))
                || typeof saved.ok !== 'boolean' || !Number.isSafeInteger(saved.status) || saved.status < 0
                || typeof saved.statusText !== 'string' || typeof saved.url !== 'string'
                || saved.headers === null || typeof saved.headers !== 'object' || Array.isArray(saved.headers)
                || !Object.values(saved.headers).every(value => typeof value === 'string')
                || saved.savedPath !== path)
              throw new Error('Ego returned an invalid binary fetch receipt');
            const {savedPath, ...metadata} = saved;
            receipt = {...metadata, downloadId: id, suggestedFilename: options.saveAs, source: 'fetch'};
            row.url = saved.url;
            row.path = savedPath;
            row.state = 'completed';
          } catch (error) {
            row.state = 'interrupted'; row.reason = String(error?.message ?? error);
            throw error;
          }
          break;
        }
        case 'download.cancel': {
          const registry = globalThis.mascDownloads;
          const current = pages === null ? args.label : pages.current.label;
          const row = registry?.rows.find(row => row.id === step.downloadId && (row.label === current || row.openers.includes(current))
            && row.source === 'native_download' && row.state === 'pending');
          const handle = registry?.handles?.get(step.downloadId);
          if (row === undefined || handle === undefined || handle.label !== row.label)
            return failure(index, 'downloadPreflight', 'no pending native Download handle on this Page; re-read downloads');
          effect = effectStarted = pageResult = true;
          await handle.download.cancel();
          receipt = {downloadId: step.downloadId, source: 'native_download', cancelReturned: true};
          break;
        }
        case 'url':
          receipt = await page.url();
          if (typeof receipt !== 'string') throw new Error('ego returned a non-text URL');
          break;
        case 'title':
          receipt = await page.title();
          if (typeof receipt !== 'string') throw new Error('ego returned a non-text title');
          break;
        case 'info':
          receipt = await page.info();
          if (receipt === null || typeof receipt !== 'object' || Array.isArray(receipt))
            throw new Error('ego returned non-object Page info');
          break;
        case 'snapshot':
          receipt = await page.snapshot(options);
          if (typeof receipt !== 'string') throw new Error('ego returned a non-text snapshot');
          break;
        case 'screenshot': {
          // The page state on each side of the picture says whether its pixels
          // belong to one viewport. The host reads the file and the states.
          const state = pageCall(args.captureState, '{}');
          const before = await page.evaluate(state);
          const part = await visiblePart(page, step);
          const path = await page.screenshot({path: args.pictures[index], ...(part === null ? {} : {clip: part.clip})});
          const after = await page.evaluate(state);
          receipt = {before, after, path, ...(step.region === undefined ? {} : {region: part.region})};
          break;
        }
        case 'waitForTimeout': await page.waitForTimeout(step.milliseconds); break;
        case 'waitForQuiet': receipt = await mascQuiet(page, args.watch, step.milliseconds); break;
        case 'events':
          // Draining consumes observations even though it does not change the site.
          // Network events go to the tab's network log (Browser_ego_page_events).
          effect = effectStarted = pageResult = true;
          receipt = await mascPageEvents(page);
          break;
        default: return failure(index, step.method, 'unsupported native Page method');
      }
    } catch (error) {
      // The SDK's mouse.up can swallow a dialog interruption as normal void.
      // It also lacks the original selector click's coordinates on this Page
      // handle. Do not synthesize cleanup or treat that void as release proof.
      // Hand the error's declared name and kind to the host, which alone
      // judges whether a holding step was refused before its press.
      return failure(index, step.method, error, {thrown: thrownError(error)});
    }
    if (holdingInput) {
      // The SDK's raw keyboard.type boundary can swallow a dialog interruption
      // into normal void. A later info() without a dialog cannot distinguish
      // that from completed typing, so do not complete this step or continue.
      if (receipt === null || typeof receipt !== 'object' || Array.isArray(receipt)) {
        let dialog;
        try { dialog = (await page.info()).dialog; }
        catch (error) { return failure(index, step.method, error); }
        return failure(index, step.method,
          'Ego returned no native action receipt; input release remains unconfirmed. Observe this Space before the next input. Never replay this step.',
          dialog ? {dialog} : {});
      }
      inputReleased = cleanReceipt(receipt);
      if (!inputReleased && !(Object.hasOwn(receipt, 'dialog') && receipt.dialog !== null
          && typeof receipt.dialog === 'object' && !Array.isArray(receipt.dialog)))
        return failure(index, step.method,
          'Ego returned an undeclared native action receipt; input release remains unconfirmed. Never replay this step.');
    }
    if (aimed !== null && inputReleased) landed = await mascLanded(page, args.watch, aimed);
    completedEffect ||= effect;
    completed.push({index, method: step.method, receipt: receipt ?? null,
      ...(landed === null ? {} : {landed}),
      ...(nativeInputWindow === null ? {} : {nativeInputWindow})});
    if (nativeInputWindow !== null && nativeInputWindow.cleanup.kind !== 'returned')
      return failure(index + 1, 'nativeCleanup',
        nativeInputError ?? 'typing completed, but native observation cleanup is unconfirmed');
    // Receipt-less non-holding effects can still open a dialog. Observe it
    // before dispatching another operation; this read never proves key-up.
    let dialog = pageResult ? null : receipt?.dialog;
    if (effect && (receipt == null || pageResult)) {
      try { dialog = (await page.info()).dialog; }
      catch (error) { return failure(index + 1, 'observation', error); }
    }
    if (dialog) return failure(nativeInputWindow === null ? index : index + 1,
      nativeInputWindow === null ? step.method : 'observation',
      'answer the JavaScript dialog before continuing', {dialog});
  }
  try {
    const snapshot = await (args.snapshotScope === 'viewport'
      ? page.snapshot() : page.snapshot({scope: args.snapshotScope}));
    if (typeof snapshot !== 'string') throw new Error('ego answered a snapshot that is not text');
    let end = Math.min(args.maxChars, snapshot.length);
    if (end > 0 && end < snapshot.length && snapshot.charCodeAt(end - 1) >= 0xD800
        && snapshot.charCodeAt(end - 1) <= 0xDBFF && snapshot.charCodeAt(end) >= 0xDC00
        && snapshot.charCodeAt(end) <= 0xDFFF) end--;
    const url = await page.url(), title = await page.title();
    return {completed, effectStarted, completedEffect, inputReleased, failure: null, urlBefore: initialUrl, url, title,
      ...(pages === null ? {} : {pages}),
      snapshot: snapshot.slice(0, end), truncated: end < snapshot.length, chars: snapshot.length};
  } catch (error) { return failure(args.steps.length, 'snapshot', error); }
}
