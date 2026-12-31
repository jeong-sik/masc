// ego's snapshot of a page, and whether its document was still arriving. ego
// answers with the part that is there and does not say that more may follow.
// The parser can finish, or another document can take the place of this one,
// while ego reads, so the page is asked before and after. A snapshot is whole
// only when both answers say so.
async function mascSnapshot(page, options) {
  const arriving = async () => {
    const answer = await page.evaluate("document.readyState === 'loading'");
    if (typeof answer !== 'boolean') throw new Error('ego did not say whether the document is still loading');
    return answer;
  };
  const before = await arriving();
  const text = await (options === undefined ? page.snapshot() : page.snapshot(options));
  if (typeof text !== 'string') throw new Error('ego answered a snapshot that is not text');
  const after = await arriving();
  return {text, documentLoading: before || after};
}
