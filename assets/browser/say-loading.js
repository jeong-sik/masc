// A document whose parser has not finished holds only the part that arrived.
// A read of what the page shows still answers, since a page can hold its
// connection open for good, and says that more may follow. The read runs
// without a pause, so the state is the one its words were read in.
const sayLoading = page => document.readyState === 'loading' ? {...page, documentLoading: true} : page;
