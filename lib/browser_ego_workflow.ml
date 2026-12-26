let native_error_script = {js|function nativeErrorObservation(error) {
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
|js}

let script = {js|async function nativeWorkflow(page, args, task, watchPage) {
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
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.click(step.selector, pointerOptions); break;
        case 'dblclick':
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.dblclick(step.selector, pointerOptions); break;
        case 'hover': effect = effectStarted = true; receipt = await page.hover(step.selector, pointerOptions); break;
        case 'dragAndDrop':
          holdingInput = effect = effectStarted = true; inputReleased = false;
          receipt = await page.dragAndDrop(step.selector, step.destination, pointerOptions);
          break;
        case 'mouse.click':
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
        case 'waitForTimeout': await page.waitForTimeout(step.milliseconds); break;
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
    completedEffect ||= effect;
    completed.push({index, method: step.method, receipt: receipt ?? null,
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
}|js}

type evaluation_timeout = {
  timeout_ms : float;
  execution_stopped : bool;
  may_have_late_effects : bool;
  page_responsive : bool;
}
type navigation_wait = Commit | Dom_content_loaded | Load | Network_idle
type navigation_timeout = {
  timeout_ms : float;
  committed : bool;
  url : string option;
  ready_state : string option;
  wait_until : navigation_wait;
}
type popup_event_error = { name : string option; code : string option; timeout_ms : float option }
type native_dialog = {
  kind : Browser_surface.dialog_kind;
  message : string;
  default_prompt : string option;
  url : string option;
  frame_id : string option;
  has_browser_handler : bool option;
}
type dialog_error = { method_ : string; session_id : string; dialog : native_dialog }
type native_error = Evaluation_timed_out of evaluation_timeout
  | Navigation_timed_out of navigation_timeout | Popup_event_failed of popup_event_error
  | Page_dialog_opened of dialog_error
module Release = Browser_ego_release
module Raw = Browser_ego_raw_type
module Window = Browser_ego_native_window
module W = Browser_lane.Native_workflow
type page_identity = { space_id : int; label : string; target_id : string;
  opened_by : Browser_surface.ego_page_origin }
type transition = { index : int; source : page_identity; popup : page_identity; selected : bool }
type pages = { source : page_identity; current : page_identity; transitions : transition list }
type outcome =
  | Completed of { reply : Yojson.Safe.t; input : Release.settled; pages : pages option }
  | Stopped of { receipt : Yojson.Safe.t; message : string;
      effect_started : bool; completed_effect : bool; input : Release.t;
      native_error : native_error option; pages : pages option;
      refused_before_press : Release.resolution option }
open Result.Syntax
let require holds refusal = if holds then Ok () else Error refusal
let get key fields = Option.to_result ~none:("workflow receipt lacks " ^ key) (List.assoc_opt key fields)
let text key fields = let* value=get key fields in match value with `String text -> Ok text
  | _ -> Error ("workflow receipt has invalid " ^ key)
let bool key fields = let* value=get key fields in match value with `Bool value -> Ok value
  | _ -> Error ("workflow receipt has invalid " ^ key)
let integer key fields = let* value=get key fields in match value with `Int value when value>=0 -> Ok value
  | _ -> Error ("workflow receipt has invalid " ^ key)
let timeout_ms fields =
  let* timeout=get "timeoutMs" fields in
  match timeout with
  | `Int value when value>=0 -> Ok (float_of_int value)
  | `Float value when Float.is_finite value && value>=0. -> Ok value
  | _ -> Error "invalid native timeout"
let optional_text key fields = match List.assoc_opt key fields with
  | None -> Ok None
  | Some (`String value) -> Ok (Some value)
  | Some _ -> Error ("invalid native " ^ key ^ " observation")
let optional_bool key fields = match List.assoc_opt key fields with
  | None -> Ok None
  | Some (`Bool value) -> Ok (Some value)
  | Some _ -> Error ("invalid native " ^ key ^ " observation")
let native_dialog value =
  let* fields=Json_decode_fields.object_fields ~context:"native dialog" ~required:["type";"message"]
    ~optional:["defaultPrompt";"url";"frameId";"hasBrowserHandler"] value in
  let* kind=text "type" fields in
  let* kind=Option.to_result ~none:"invalid native dialog type" (Browser_surface.dialog_kind_of_wire kind) in
  let* message=text "message" fields in
  let* default_prompt=optional_text "defaultPrompt" fields in
  let* url=optional_text "url" fields in let* frame_id=optional_text "frameId" fields in
  let* has_browser_handler=optional_bool "hasBrowserHandler" fields in
  Ok {kind;message;default_prompt;url;frame_id;has_browser_handler}
let native_error fields = match List.assoc_opt "eventError" fields,List.assoc_opt "nativeError" fields with
  | Some value,None ->
    let* fields=Json_decode_fields.object_fields ~context:"popup event error" ~required:[] ~optional:["name";"code";"timeoutMs"] value in
    let* name=optional_text "name" fields in let* code=optional_text "code" fields in
    let* timeout_ms=match List.assoc_opt "timeoutMs" fields with
      | None -> Ok None | Some _ -> timeout_ms fields |> Result.map Option.some in
    Ok (Some (Popup_event_failed {name;code;timeout_ms}))
  | Some _,Some _ -> Error "popup event failure cannot claim another native error"
  | None,value -> match value with
  | None -> Ok None
  | Some value ->
    let* code=match value with `Assoc fields -> text "code" fields
      | _ -> Error "native error is not an object" in
    match code with
    | "EGO_PAGE_DIALOG_OPENED" ->
    let* fields=Json_decode_fields.object_fields ~context:"native error" ~required:["code";"method";"sessionId";"dialog"] value in
    let* method_=text "method" fields in let* session_id=text "sessionId" fields in
    let* value=get "dialog" fields in let* dialog=native_dialog value in
    Ok (Some (Page_dialog_opened {method_;session_id;dialog}))
    | "EGO_PAGE_EVALUATION_TIMED_OUT" ->
    let* fields=Json_decode_fields.object_fields ~context:"native error"
      ~required:["code";"timeoutMs";"executionStopped";"mayHaveLateEffects";"pageResponsive"] value in
    let* timeout_ms=timeout_ms fields in
    let* execution_stopped=bool "executionStopped" fields in
    let* may_have_late_effects=bool "mayHaveLateEffects" fields in
    let* page_responsive=bool "pageResponsive" fields in
    Ok (Some (Evaluation_timed_out {timeout_ms;execution_stopped;may_have_late_effects;page_responsive}))
    | "EGO_NAVIGATION_TIMEOUT" ->
    let* fields=Json_decode_fields.object_fields ~context:"native error" ~required:["code";"timeoutMs";"committed";"waitUntil"]
      ~optional:["url";"readyState"] value in
    let* timeout_ms=timeout_ms fields in let* committed=bool "committed" fields in
    let* url=optional_text "url" fields in let* ready_state=optional_text "readyState" fields in
    let* requested=text "waitUntil" fields in
    let* wait_until=match requested with
      | "commit" -> Ok Commit | "domcontentloaded" -> Ok Dom_content_loaded
      | "load" -> Ok Load | "networkidle" -> Ok Network_idle
      | _ -> Error "invalid native navigation lifecycle" in
    Ok (Some (Navigation_timed_out {timeout_ms;committed;url;ready_state;wait_until}))
    | _ -> Error "unsupported native workflow error code"
let validate_native_error value =
  let* observed=native_error ["nativeError",value] in
  match observed with
  | Some _ -> Ok value
  | None -> Error "missing native SDK diagnostic"
let saved_fetch_receipt filename value =
  let* fields=Json_decode_fields.object_fields ~context:"saved fetch receipt"
    ~required:["ok";"status";"statusText";"url";"headers";"downloadId";"suggestedFilename";"source"] value in
  let* _=bool "ok" fields in let* _=integer "status" fields in
  let* _=text "statusText" fields in let* _=text "url" fields in
  let* headers=get "headers" fields in
  let* ()=match headers with
    | `Assoc headers when List.length headers=List.length (List.sort_uniq String.compare (List.map fst headers))
        && List.for_all (function _,`String _ -> true | _,_ -> false) headers -> Ok ()
    | _ -> Error "invalid saved fetch headers" in
  let* id=text "downloadId" fields in
  let* ()=match Uuidm.of_string id with Some uuid when Uuidm.to_string uuid=id -> Ok ()
    | None|Some _ -> Error "invalid saved fetch download ID" in
  let* name=text "suggestedFilename" fields in let* source=text "source" fields in
  if name=filename && source="fetch" then Ok () else Error "saved fetch provenance does not match its request"
let observation_receipt (step:W.step) value =
  let* ()=match W.fetch_save_name step with None -> Ok () | Some filename -> saved_fetch_receipt filename value in
  let valid=match step.action with
    | W.Url|Title|Snapshot -> (match value with `String _ -> true | _ -> false)
    | Info -> (match value with `Assoc _ -> true | _ -> false)
    | Events -> (match value with `List _ -> true | _ -> false)
    | Wait_for_timeout _ -> value=`Null
    | Cancel_download id ->
      (match Json_decode_fields.object_fields ~context:"download cancel receipt" ~required:["downloadId";"source";"cancelReturned"] value with
       | Error _ -> false
       | Ok fields -> List.assoc_opt "downloadId" fields=Some (`String id)
           && List.assoc_opt "source" fields=Some (`String "native_download")
           && List.assoc_opt "cancelReturned" fields=Some (`Bool true))
    | Click _|Click_and_wait_for_popup _|Double_click _|Hover _|Drag_and_drop _|Mouse_click _|Mouse_move _|Mouse_wheel _
    | Fill _|Press _|Focus _|Reload|Keyboard_type _|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
    | Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
    | Evaluate _|Wait_for_function _|Fetch _ -> true in
  if valid then Ok () else Error ("invalid native " ^ W.method_name step.action ^ " observation receipt")
let page_identity_of_json value =
  let* fields=Json_decode_fields.object_fields ~context:"workflow Page" ~required:["spaceId";"label";"targetId";"openedBy"] value in
  let* space_id=integer "spaceId" fields in
  let* page=Browser_surface.ego_page_of_json (`Assoc (List.remove_assoc "spaceId" fields)) in
  match page.label with
  | Some label -> Ok {space_id;label;target_id=page.target_id;opened_by=page.opened_by}
  | None -> Error "workflow Page must remain managed"
(* The steps whose receipt or failure is read in a way of its own. *)
type role = Popup_trigger | Raw_typing | Selector_press | Download_cancel | Other
let role (step:W.step) = match step.action with
  | Click_and_wait_for_popup _ -> Popup_trigger
  | Keyboard_type _ -> Raw_typing
  | Press _ -> Selector_press
  | Cancel_download _ -> Download_cancel
  | Click _|Double_click _|Hover _|Drag_and_drop _|Mouse_click _|Mouse_move _|Mouse_wheel _
  | Fill _|Focus _|Reload|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
  | Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
  | Evaluate _|Wait_for_function _|Fetch _|Url|Title|Info|Snapshot|Events|Wait_for_timeout _ -> Other
let popup_step step = role step = Popup_trigger
let raw_step step = role step = Raw_typing
let popup_at (request:W.t) index =
  match List.nth_opt request.steps index with Some step -> popup_step step | None -> false
(* The steps that call the SDK's page.click, page.dblclick or page.dragAndDrop. *)
let refusable_gesture (step:W.step) = match step.action with
  | Click _ | Click_and_wait_for_popup _ -> Some Release.Click
  | Double_click _ -> Some Release.Double_click
  | Drag_and_drop _ -> Some Release.Drag_and_drop
  | Hover _|Mouse_click _|Mouse_move _|Mouse_wheel _
  | Fill _|Press _|Focus _|Reload|Keyboard_type _|Keyboard_insert_text _|Keyboard_paste _|Keyboard_press _
  | Select_option _|Goto _|Wait_for_url _|Wait_for_selector _|Wait_for_load_state _
  | Evaluate _|Wait_for_function _|Fetch _|Cancel_download _|Url|Title|Info|Snapshot|Events|Wait_for_timeout _ -> None
let window_page (identity:page_identity) =
  {Window.space_id=identity.space_id;native={Browser_surface.label=Some identity.label;
    target_id=identity.target_id;opened_by=identity.opened_by}}
let page_at (pages:pages) index =
  List.fold_left (fun current (transition:transition) ->
    if transition.selected && transition.index<index then transition.popup else current) pages.source pages.transitions
let pages_of_json (request:W.t) ~windows ~count fields =
  match List.assoc_opt "pages" fields with
  | None -> Ok None
  | Some value ->
    let* ()=if List.exists popup_step request.steps || List.exists raw_step request.steps then Ok ()
      else Error "workflow declared unrequested Page identities" in
    let* fields=Json_decode_fields.object_fields ~context:"workflow pages" ~required:["source";"current";"transitions"] value in
    let page key=let* value=get key fields in page_identity_of_json value in
    let* source=page "source" in let* current=page "current" in
    let* ()=match windows with
      | Some context when window_page source<>Raw.source context -> Error "workflow source Page disagrees with native typing context"
      | None|Some _ -> Ok () in
    let* rows=get "transitions" fields in
    let* rows=match rows with `List rows -> Ok rows | _ -> Error "workflow Page transitions must be an array" in
    let rec decode previous active acc = function
      | [] -> if active=current then Ok (List.rev acc) else Error "workflow current Page disagrees with its transitions"
      | value::rest ->
        let* fields=Json_decode_fields.object_fields ~context:"workflow transition" ~required:["index";"source";"popup";"selected"] value in
        let* index=integer "index" fields in let* selected=bool "selected" fields in
        let* raw=get "source" fields in let* observed=page_identity_of_json raw in
        let* raw=get "popup" fields in let* popup=page_identity_of_json raw in
        let* ()=if index>previous && popup_at request index && observed=active
            && popup.space_id=source.space_id && popup.label<>active.label
            && popup.target_id<>active.target_id
            && (if selected then index<count else index=count && rest=[])
          then Ok () else Error "workflow popup identity or progress does not match the request" in
        let transition={index;source=observed;popup;selected} in
        decode index (if selected then popup else active) (transition::acc) rest in
    let* transitions=decode (-1) source [] rows in
    let* ()=if List.mapi (fun index step -> index,step) request.steps |> List.for_all (fun (index,step) ->
        index>=count || not (popup_step step) || List.exists (fun transition -> transition.index=index && transition.selected) transitions)
      then Ok () else Error "completed popup step has no canonical Page transition" in
    Ok (Some {source;current;transitions})
let pending_action (request:W.t) ~count fields =
  match List.assoc_opt "pendingAction" fields with
  | None -> Ok None
  | Some value ->
    let* fields=Json_decode_fields.object_fields ~context:"pending popup trigger" ~required:["index";"method";"receipt"] value in
    let* index=integer "index" fields in let* method_=text "method" fields in
    let* receipt=get "receipt" fields in
    if index=count && method_="clickAndWaitForPopup" && popup_at request index
    then Ok (Some (index,Release.answer_of_json receipt))
    else Error "pending popup trigger does not match the request"
let receipts_do_not_show reason =
  "workflow reports a released input that its receipts do not show: " ^ Release.describe reason

(* ------------------------------------------------------------------ *)
(* The steps that the script completed *)

(* Each row is the next step of the request. *)
type progress =
  { count : int
  ; remaining : W.step list
  ; has_effect : bool
  ; answers : (int * Release.answer) list
      (* the SDK's answer for each input-holding step that returned *)
  ; rows : Yojson.Safe.t list  (* to publish: no private capture is in them *)
  ; cleanup_pending : bool
      (* the last step typed, and its native observation may still be there *)
  }

(* Raw typing returns nothing. What it did is read from its native window. *)
let typing_row ~window index row receipt =
  let* () = require (receipt = `Null) "raw typing cannot claim a native action receipt" in
  let* capture = get "nativeInputWindow" row in
  let* outcome = window index capture in
  match outcome with
  | Raw.Completed { expected; completion; cleanup } ->
    let+ answer = Release.answer_of_window ~expected completion in
    ( Some answer
    , [ "nativeCompletion", Window.public_summary completion ]
    , cleanup <> Raw.Returned )
  | Raw.Not_entered _ | Raw.Entered_unconfirmed _ ->
    Error "completed raw typing has no verified native tail"
;;

let receipt_row (step : W.step) row receipt =
  let+ () =
    require
      (not (List.mem_assoc "nativeInputWindow" row))
      "non-raw step claimed a native typing window"
  in
  let answer =
    if W.holds_input step.action then Some (Release.answer_of_json receipt) else None
  in
  answer, [], false
;;

let next_step ~window progress value =
  let index = progress.count in
  let* () =
    require
      (not progress.cleanup_pending)
      "workflow continued after unconfirmed native cleanup"
  in
  let* row =
    Json_decode_fields.object_fields
      ~context:"workflow step receipt"
      ~required:[ "index"; "method"; "receipt" ]
      ~optional:[ "nativeInputWindow" ]
      value
  in
  let* observed = integer "index" row in
  let* method_ = text "method" row in
  let* receipt = get "receipt" row in
  match progress.remaining with
  | [] -> Error "workflow completed more steps than requested"
  | step :: remaining ->
    let* () =
      require
        (observed = index && String.equal method_ (W.method_name step.action))
        "workflow completed steps do not match the request"
    in
    let* () = observation_receipt step receipt in
    let+ answer, completion, cleanup_pending =
      if raw_step step
      then typing_row ~window index row receipt
      else receipt_row step row receipt
    in
    { count = index + 1
    ; remaining
    ; has_effect = progress.has_effect || W.is_effect step.action
    ; answers =
        (match answer with
         | Some answer -> (index, answer) :: progress.answers
         | None -> progress.answers)
    ; rows =
        `Assoc
          ([ "index", `Int index; "method", `String method_; "receipt", receipt ]
           @ completion)
        :: progress.rows
    ; cleanup_pending
    }
;;

let completed_steps ~window (request : W.t) values =
  let start =
    { count = 0
    ; remaining = request.steps
    ; has_effect = false
    ; answers = []
    ; rows = []
    ; cleanup_pending = false
    }
  in
  let+ newest_first =
    List.fold_left
      (fun progress value -> Result.bind progress (fun progress -> next_step ~window progress value))
      (Ok start)
      values
  in
  { newest_first with
    answers = List.rev newest_first.answers
  ; rows = List.rev newest_first.rows
  }
;;

(* ------------------------------------------------------------------ *)
(* What the script says of the whole run *)

type report =
  { fields : (string * Yojson.Safe.t) list
  ; started : bool
  ; completed_effect : bool
  ; input_released : bool
  ; pages : pages option
  ; progress : progress
  ; pending : (int * Release.answer) option
      (* a popup trigger that returned, whose popup is not selected *)
  }

let published report failure =
  `Assoc
    (List.map
       (fun (key, value) ->
          ( key
          , match key with
            | "completed" -> `List report.progress.rows
            | "failure" -> failure
            | _ -> value ))
       report.fields)
;;

let finished (request : W.t) report =
  let { fields; progress; input_released; pages; _ } = report in
  let* () =
    require
      (progress.remaining = []
       && report.pending = None
       && report.started = progress.has_effect
       && input_released
       && not progress.cleanup_pending)
      "workflow success omitted requested steps, cleanup or input release"
  in
  let* input =
    match Release.heard ~says_released:input_released progress.answers None with
    | Release.Agreed (Settled settled) -> Ok settled
    | Agreed (Unconfirmed reason) | Contradicted reason ->
      Error (receipts_do_not_show reason)
  in
  let* url_before = text "urlBefore" fields in
  let* () =
    require
      (String.equal url_before request.expected_url)
      "workflow starting URL does not match request"
  in
  let* _ = text "url" fields in
  let* _ = text "title" fields in
  let* _ = text "snapshot" fields in
  let* truncated = bool "truncated" fields in
  let* chars = integer "chars" fields in
  let+ () =
    require (truncated = (chars > request.max_chars)) "workflow snapshot cut flags disagree"
  in
  Completed { reply = published report `Null; input; pages }
;;

(* ------------------------------------------------------------------ *)
(* A run that stopped *)

(* A raw typing that failed: whether the step was entered, and why its end is
   not known. *)
let typing_failure ~window { progress; pending; _ } ~index ~method_ failed =
  match method_, List.assoc_opt "nativeInputWindow" failed with
  | "nativeTyping", Some capture when index = progress.count && pending = None ->
    (match progress.remaining with
     | step :: _ when raw_step step ->
       let* outcome = window index capture in
       (match outcome with
        | Raw.Completed _ -> Error "failed native typing already has a verified completion"
        | Raw.Not_entered reason -> Ok (Some (false, reason))
        | Raw.Entered_unconfirmed reason -> Ok (Some (true, reason)))
     | [] | _ :: _ -> Error "native typing failure does not match its requested step")
  | "nativeTyping", (Some _ | None) ->
    Error "native typing failure has no private native capture"
  | _, Some _ -> Error "non-raw failure claimed a native typing window"
  | _, None -> Ok None
;;

let failure_diagnostic ~method_ failed =
  let claims key = List.mem_assoc key failed in
  let* () =
    match method_ with
    | "nativeTyping" | "nativeCleanup" ->
      require
        (not (claims "dialog" || claims "eventError"))
        "native typing claimed unrelated SDK diagnostics"
    | _ -> Ok ()
  in
  let* () =
    require
      (String.equal method_ "popupWait" || not (claims "eventError"))
      "popup event diagnostics do not match the failed operation"
  in
  match native_error failed with
  | Ok observed -> Ok observed
  (* A malformed diagnostic from the separately failed nonholding cleanup
     cannot erase an already authenticated raw tail or become public JSON. *)
  | Error _ when String.equal method_ "nativeCleanup" -> Ok None
  | Error detail -> Error detail
;;

(* What the place where a run stopped says: whether an effect had begun by
   then, and, when the failed step holds input, what the SDK gave for it in
   place of a clean answer. The place is one of the script's own, or the method
   of the step that it was running. *)
let stopped_at (request : W.t) { progress; pending; _ } ~index ~method_ ~typing failed =
  let { count; remaining; has_effect; cleanup_pending; _ } = progress in
  let asked = List.nth_opt request.steps index in
  let at_next = index = count in
  let before wanted =
    at_next
    &&
    match asked with
    | Some step -> role step = wanted
    | None -> false
  in
  let when_ holds stopped =
    let+ () = require holds "workflow failure does not match its progress" in
    stopped
  in
  let no_step_entered = has_effect, None in
  match method_ with
  | "nativeTyping" ->
    (match typing with
     | Some (true, reason) ->
       let why = Release.Native_window_unconfirmed (Raw.failure_reason reason) in
       Ok (true, Some (index, Release.of_unreleased why))
     | Some (false, _) -> Ok (true, None)
     | None -> Error "native typing failure has no typed outcome")
  | "nativeCleanup" -> when_ (at_next && count > 0 && cleanup_pending) no_step_entered
  | "initialUrl" | "pageIdentity" -> when_ (at_next && count = 0 && pending = None) no_step_entered
  | "popupPreflight" -> when_ (before Popup_trigger && pending = None) no_step_entered
  | "popupWait" | "popupIdentity" ->
    when_ (before Popup_trigger && Option.is_some pending) (true, None)
  | "downloadPreflight" -> when_ (before Download_cancel) no_step_entered
  | "inputPreflight" -> when_ (before Selector_press) no_step_entered
  | "observation" -> when_ (at_next && count > 0) no_step_entered
  | "snapshot" when at_next && remaining = [] -> Ok no_step_entered
  | _ ->
    (match asked with
     | Some step when String.equal method_ (W.method_name step.action) ->
       let holds = W.holds_input step.action in
       if at_next
       then (
         (* A thrown click, double click or drag is a refusal before its press only when
            the SDK error's declared name and kind say so; anything else gave no answer. *)
         let thrown = Option.value (List.assoc_opt "thrown" failed) ~default:`Null in
         let answer = Release.answer_of_error (refusable_gesture step) thrown in
         Ok
           ( has_effect || W.is_effect step.action
           , if holds && pending = None then Some (index, answer) else None ))
       else
         (* A step that returned, and left a dialog open. *)
         when_
           (index + 1 = count && List.mem_assoc "dialog" failed)
           ( has_effect
           , if holds
             then Some (index, Release.of_unreleased Release.Receipt_with_dialog)
             else None )
     | Some _ | None -> Error "workflow failed method does not match its step")
;;

(* The failure as a caller may read it. The raw SDK error is only for the judge,
   and a run that typed gives no words of its own: they could hold the text. *)
let public_failure ~windowed ~typing ~native_error ~refused ~index ~method_ ~message failed =
  let message =
    match typing with
    | Some _ -> "native typing completion is unconfirmed; never replay this step"
    | None when windowed ->
      "native workflow stopped; inspect progress before continuing; never replay uncertain input"
    | None -> message
  in
  let kept =
    List.filter_map
      (fun ((key, _) as field) ->
         match key with
         | "message" -> Some (key, `String message)
         | "thrown" -> None
         | "nativeError" when Option.is_none native_error -> None
         | _ -> Some field)
      failed
  in
  let shown =
    match typing with
    | Some (_, reason) ->
      [ "message", `String message
      ; "index", `Int index
      ; "method", `String method_
      ; "nativeInput", Raw.public_failure reason
      ]
      @ List.filter (fun (key, _) -> String.equal key "nativeError") kept
    | None ->
      kept
      @ Option.fold refused ~none:[] ~some:(fun resolution ->
        [ ( "refusedBeforePress"
          , `Assoc [ "kind", `String (Release.resolution_to_wire resolution) ] )
        ])
  in
  `Assoc shown, message
;;

let stopped ~windowed ~window (request : W.t) report failure =
  let { started; completed_effect; input_released; pages; progress; pending; _ } = report in
  let { count; answers; cleanup_pending; _ } = progress in
  let* failed =
    Json_decode_fields.object_fields
      ~context:"workflow failure"
      ~required:[ "index"; "method"; "message" ]
      ~optional:[ "dialog"; "nativeError"; "eventError"; "nativeInputWindow"; "thrown" ]
      failure
  in
  let* index = integer "index" failed in
  let* method_ = text "method" failed in
  let* message = text "message" failed in
  let* () =
    require
      (cleanup_pending = String.equal method_ "nativeCleanup")
      "workflow native cleanup failure disagrees with progress"
  in
  let every_popup_came_before =
    match pages with
    | None -> true
    | Some pages ->
      List.for_all (fun (transition : transition) -> transition.index < count) pages.transitions
  in
  let* () =
    require
      ((not cleanup_pending) || (pending = None && every_popup_came_before))
      "workflow progressed after unconfirmed native cleanup"
  in
  let* typing = typing_failure ~window report ~index ~method_ failed in
  let* native_error = failure_diagnostic ~method_ failed in
  let* expected_started, entered = stopped_at request report ~index ~method_ ~typing failed in
  let* () =
    require (started = expected_started) "workflow failed-step effect flag disagrees"
  in
  (* The failed step is one more answer for the same rule as the completed ones. *)
  let+ input =
    match
      Release.heard
        ~says_released:input_released
        (answers @ Option.to_list pending)
        entered
    with
    | Release.Agreed judged -> Ok judged
    | Contradicted reason -> Error (receipts_do_not_show reason)
  in
  let refused_before_press =
    match entered with
    | Some (_, Release.Refused_before_press resolution) -> Some resolution
    | Some
        ( _
        , ( Release.Receipt_without_dialog
          | Release.Native_window_tail _
          | Release.Unreleased _ ) )
    | None -> None
  in
  let shown, message =
    public_failure
      ~windowed
      ~typing
      ~native_error
      ~refused:refused_before_press
      ~index
      ~method_
      ~message
      failed
  in
  Stopped
    { receipt = published report shown
    ; message
    ; effect_started = started
    ; completed_effect
    ; input
    ; native_error
    ; pages
    ; refused_before_press
    }
;;

let decode ~windows (request : W.t) receipt =
  let* fields =
    Json_decode_fields.object_fields
      ~context:"workflow receipt"
      ~required:[ "completed"; "effectStarted"; "completedEffect"; "inputReleased"; "failure" ]
      ~optional:
        [ "urlBefore"; "url"; "title"; "snapshot"; "truncated"; "chars"; "pages"; "pendingAction" ]
      receipt
  in
  let asks_for step_is = List.exists step_is request.steps in
  let* started = bool "effectStarted" fields in
  let* completed_effect = bool "completedEffect" fields in
  let* input_released = bool "inputReleased" fields in
  let* () =
    require
      (input_released
       || (started && asks_for (fun (step : W.step) -> W.holds_input step.action)))
      "workflow claims a held input without an input-holding effect"
  in
  let* raw = get "completed" fields in
  let* completed =
    match raw with
    | `List values -> Ok values
    | _ -> Error "workflow completed is not an array"
  in
  let* pages = pages_of_json request ~windows ~count:(List.length completed) fields in
  let* () =
    require
      ((not started) || Option.is_some pages || not (asks_for popup_step || asks_for raw_step))
      "started workflow omitted its source Page identity"
  in
  let window index capture =
    match windows, pages with
    | Some context, Some pages ->
      Raw.decode context ~index ~current:(window_page (page_at pages index)) capture
    | None, _ | _, None -> Error "native typing has no Host-owned Page and pending context"
  in
  let* progress = completed_steps ~window request completed in
  let* pending = pending_action request ~count:progress.count fields in
  let* () =
    require
      (completed_effect = (progress.has_effect || Option.is_some pending)
       && ((not completed_effect) || started))
      "workflow effect flags do not match completed steps"
  in
  let report =
    { fields; started; completed_effect; input_released; pages; progress; pending }
  in
  let* failure = get "failure" fields in
  match failure with
  | `Null -> finished request report
  | `Assoc _ -> stopped ~windowed:(Option.is_some windows) ~window request report failure
  | _ -> Error "workflow failure must be null or an object"
;;
