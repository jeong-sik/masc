/**
 * The script a Google Form runs to hand each answer to a masc Bearer webhook.
 * It is pasted into the form's own script project, so it runs as the person
 * who runs installTriggers and needs no Cloud app or OAuth client.
 */

import { mascDestinationLines } from './patchbay-apps-script'

// Only a question that the operator lists is sent. A question that is added or
// renamed later then stays in the form, where a list of questions to hold back
// would let its answers out.
//
// An answer sent twice has the same id and the same body, so the receiver
// keeps one. The id also holds the submission time. Google does not document
// which time an edited answer carries: with a new one the edit is a new
// delivery, and with the old one the receiver refuses the second body and the
// run shows as failed at Google. Nor does it document whether the ID of an
// answer is the key of the link that edits it, so only a digest of it is sent.
export function buildGoogleFormsExample(url: string, token?: string): string {
  return [
    ...mascDestinationLines(url, token),
    '',
    '// 보낼 질문의 제목을 그대로 적으세요. 여기 적은 질문의 답만 Keeper 와 Keeper 가 쓰는 모델에 전해집니다.',
    '// 비워 두고 installTriggers 를 실행하면 이 폼의 질문 제목을 알려 줍니다.',
    'const SEND_QUESTIONS = [];',
    '',
    '// 적은 질문이 폼에 없으면 보내지 않고 멈춥니다. 폼에서 제목을 바꾸면 위 목록도 같이 고치세요.',
    'function checkQuestions(form) {',
    '  const type = FormApp.ItemType;',
    '  const layout = [type.SECTION_HEADER, type.PAGE_BREAK, type.IMAGE, type.VIDEO];',
    '  const titles = form.getItems()',
    '    .filter(function (item) { return layout.indexOf(item.getType()) < 0; })',
    '    .map(function (item) { return item.getTitle(); });',
    "  if (SEND_QUESTIONS.length === 0) throw new Error('SEND_QUESTIONS 에 보낼 질문을 적으세요. 이 폼의 질문: ' + JSON.stringify(titles));",
    '  const missing = SEND_QUESTIONS.filter(function (title) { return titles.indexOf(title) < 0; });',
    "  if (missing.length > 0) throw new Error('SEND_QUESTIONS 에 폼에 없는 질문이 있습니다: ' + missing.join(', '));",
    '}',
    '',
    '// 표로 묻는 질문의 답은 줄 이름과 함께 보냅니다.',
    'function answerOf(itemResponse) {',
    '  const item = itemResponse.getItem();',
    '  const answer = itemResponse.getResponse();',
    '  function byRow(rows) {',
    '    return rows.map(function (row, index) { return { row: row, answer: answer[index] }; });',
    '  }',
    '  if (item.getType() === FormApp.ItemType.GRID) return byRow(item.asGridItem().getRows());',
    '  if (item.getType() === FormApp.ItemType.CHECKBOX_GRID) return byRow(item.asCheckboxGridItem().getRows());',
    '  return answer;',
    '}',
    '',
    '// 고친 답도 같은 값이 나와서 앞의 답과 짝을 지을 수 있습니다. Google 의 응답 ID 는 그대로 보내지 않습니다.',
    'function responseKey(form, response) {',
    "  const text = form.getId() + ' ' + response.getId();",
    '  return Utilities.base64EncodeWebSafe(Utilities.computeDigest(Utilities.DigestAlgorithm.SHA_256, text));',
    '}',
    '',
    '// 답이 들어올 때마다 부릅니다. Google 이 기록한 응답자의 메일 주소는 보내지 않습니다.',
    '// masc 에 닿지 못한 답은 다시 보내지 않고 설문에만 남습니다. Apps Script 의 실행 기록에 실패로 보입니다.',
    'function onFormAnswered(e) {',
    '  checkQuestions(e.source);',
    '  const response = e.response;',
    '  const submittedAt = response.getTimestamp();',
    '  const key = responseKey(e.source, response);',
    '  UrlFetchApp.fetch(MASC_URL, {',
    "    method: 'post',",
    "    contentType: 'application/json',",
    "    headers: { Authorization: 'Bearer ' + MASC_TOKEN },",
    '    payload: JSON.stringify({',
    "      id: 'google-form:' + key + ':' + submittedAt.getTime(),",
    "      kind: 'form_answered',",
    '      detail: {',
    '        form: e.source.getTitle(),',
    '        response_key: key,',
    '        submitted_at: submittedAt.toISOString(),',
    '        answers: response.getItemResponses()',
    '          .filter(function (itemResponse) { return SEND_QUESTIONS.indexOf(itemResponse.getItem().getTitle()) >= 0; })',
    '          .map(function (itemResponse) {',
    '            return { question: itemResponse.getItem().getTitle(), answer: answerOf(itemResponse) };',
    '          }),',
    '      },',
    '    }),',
    '  });',
    '}',
    '',
    '// 보낼 질문을 적은 뒤 한 번 실행하세요. 다시 실행해도 이 트리거는 하나만 남습니다.',
    'function installTriggers() {',
    '  const form = FormApp.getActiveForm();',
    '  checkQuestions(form);',
    '  ScriptApp.getProjectTriggers().forEach(function (trigger) {',
    "    if (trigger.getHandlerFunction() === 'onFormAnswered') ScriptApp.deleteTrigger(trigger);",
    '  });',
    "  ScriptApp.newTrigger('onFormAnswered').forForm(form).onFormSubmit().create();",
    '}',
  ].join('\n')
}
