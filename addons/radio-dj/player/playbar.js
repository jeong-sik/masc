// The player owns provider events. This view only observes the submitted
// show and requests controls for the episode already bound to this page.
function createPlaybar(request) {
  const get = id => document.getElementById(id);
  const providers = { youtube: 'YouTube', apple_music: 'Apple Music', spotify: 'Spotify', file: '보유 음원' };
  const kinds = { speech: 'DJ 멘트', answer: '청취자 답변', panel: '패널 이야기' };
  const replies = {
    pending: '접수됨', queued: '낭독 대기', answered: '답변 도착', spoken: '낭독 완료', unconfirmed: '낭독 미확인',
  };
  const labels = {
    accepted: '방송 준비', playing: '방송 중', awaiting_listener: '재생 대기',
    completed: '방송 종료', stopped: '중지됨', interrupted: '중단됨',
    failed: '재생 오류', receipt_unavailable: '기록 확인 필요',
  };
  const form = get('mailForm');
  const body = get('body');
  let selection = null;
  let mailbox = null;
  let submitted = null;
  let acknowledged = null;
  let recent = null;
  let sending = false;
  let operating = false;
  let available = false;

  function notice(value, error = false) {
    get('notice').textContent = value;
    get('notice').toggleAttribute('data-error', error);
  }

  function canSend() {
    const length = new TextEncoder().encode(body.value).length;
    get('length').textContent = length.toLocaleString('ko-KR') + ' / 1,500 B';
    get('length').toggleAttribute('data-error', length > 1500);
    get('send').disabled = !body.value.trim() || length > 1500;
  }

  function updateButtons() {
    const live = available && recent?.active && !recent.pending_control;
    get('compose').disabled = !live || sending || recent?.phase === 'receipt_unavailable';
    get('skip').hidden = !live || recent.current?.kind !== 'music';
    get('stop').hidden = !available || !recent?.active;
    get('stop').disabled = operating || recent?.pending_control === 'stop';
    get('skip').disabled = operating;
  }

  async function control(command) {
    const data = { command };
    if (command === 'skip') data.segment_index = recent.segment_index;
    operating = true;
    updateButtons();
    get('controlNotice').textContent = '';
    try {
      await request('/control', data);
    } catch (error) {
      get('controlNotice').textContent = error.message === 'stale_segment'
        ? '이미 다음 순서입니다.' : '제어 결과를 확인하지 못했습니다. 현재 순서를 확인해 주세요.';
    } finally {
      operating = false;
      updateButtons();
    }
  }

  function showMail(mail) {
    mailbox = mail;
    const item = mail?.item;
    get('entry').hidden = !item;
    get('empty').hidden = !!item;
    get('older').disabled = !mail?.older;
    get('newer').disabled = !mail?.newer;
    if (!item) return;
    get('kind').textContent = item.kind === 'question' ? '질문' : '의견';
    get('question').textContent = item.text;
    if (acknowledged === item.message_id && item.answer !== null) {
      acknowledged = null;
      if (!sending && !get('notice').hasAttribute('data-error')) notice('');
    }
    get('delivery').textContent = item.state === 'pending' && item.notification === 'unconfirmed'
      ? '접수됨 · DJ 알림 미확인' : replies[item.state];
    get('reply').hidden = item.answer === null;
    get('answer').textContent = item.answer ?? '';
  }

  function refreshMail(messageId) {
    selection = messageId;
    const cursor = selection;
    void request('/state', cursor ? { message_id: cursor } : {}).then(state => {
      if (selection === cursor) showMail(state.playbar.mail);
    }).catch(() => notice('사연을 가져오지 못했습니다. 다시 확인해 주세요.', true));
  }

  function show(view, cursor, browser, ended) {
    available = true;
    recent = view;
    document.body.classList.toggle('live', view.active);
    get('lamp').textContent = labels[view.phase] ?? '상태 확인 중';
    get('cover').hidden = browser;
    const cue = view.current;
    get('sourceLabel').textContent = cue?.provider ? providers[cue.provider] : 'KEEPER DJ';
    get('cue').textContent = cue?.kind === 'music' ? cue.title : kinds[cue?.kind] ?? get('lamp').textContent;
    get('artist').textContent = cue?.kind === 'panel' ? cue.title : cue?.artist ?? '';
    get('progress').hidden = !view.segments_total;
    if (view.segments_total) {
      const finished = view.played + view.skipped;
      get('meter').max = view.segments_total;
      get('meter').value = finished;
      get('position').textContent = '진행 ' + finished + ' / ' + view.segments_total;
      const next = view.next;
      get('next').textContent = next ? '다음  ·  ' + (kinds[next.kind] ?? next.title) : '';
    }
    get('reload').hidden = !ended;
    if (selection === cursor) showMail(view.mail);
    updateButtons();
  }

  function disconnect() {
    available = false;
    document.body.classList.remove('live');
    get('lamp').textContent = '연결 끊김';
    get('reload').hidden = true;
    updateButtons();
  }

  body.addEventListener('input', canSend);
  form.addEventListener('change', () => {
    body.placeholder = form.elements.kind.value === 'question'
      ? 'DJ에게 궁금한 점을 남겨 주세요.' : '듣고 있는 방송에 대한 의견을 남겨 주세요.';
  });
  form.addEventListener('submit', async event => {
    event.preventDefault();
    if (sending || get('compose').disabled || get('send').disabled) return;
    const text = body.value;
    const kind = form.elements.kind.value;
    if (submitted?.text !== text || submitted.kind !== kind) {
      submitted = { text, kind, message_id: crypto.randomUUID() };
    }
    sending = true;
    updateButtons();
    notice('사연을 보내고 있습니다.');
    try {
      const item = await request('/message', submitted);
      submitted = null;
      acknowledged = item.message_id;
      body.value = '';
      canSend();
      notice(item.notification === 'manual'
        ? '사연을 저장했습니다. DJ에게 받은함 확인을 요청해 주세요.' : '사연을 저장했습니다.');
      refreshMail(item.message_id);
    } catch (error) {
      notice(error.message === 'show_not_live' ? '이 방송의 접수가 끝났습니다.'
        : '접수를 확인하지 못했습니다. 같은 내용으로 다시 보내면 중복 접수되지 않습니다.', true);
    } finally {
      sending = false;
      updateButtons();
    }
  });
  get('older').onclick = () => refreshMail(mailbox?.older);
  get('newer').onclick = () => refreshMail(mailbox?.newer);
  get('reload').onclick = () => refreshMail(selection);
  get('stop').onclick = () => void control('stop');
  get('skip').onclick = () => void control('skip');
  return { show, disconnect, selection: () => selection };
}
