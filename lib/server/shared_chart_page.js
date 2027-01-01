// Draws the charts of a shared page (Server_shared_chart_page), after the
// script that gives mascCharts. Until this ends the reader sees the page in the
// frame, with its tables, and a browser without scripts keeps showing that.
{
  const held = document.querySelector('iframe').getAttribute('srcdoc')
  const page = new DOMParser().parseFromString(held, 'text/html')
  // The frame attaches a declarative shadow root and this parser does not, so
  // a page with one stays in the frame.
  if (page.querySelector('template[shadowrootmode]') === null) {
    // The policy lets none of the page's own scripts run, but a document that
    // may run scripts also follows a refresh, which would take the reader elsewhere.
    for (const refresh of page.querySelectorAll('meta[http-equiv="refresh" i]')) refresh.remove()
    mascCharts.enhanceMascChartFigures(page)
    // The nodes move as they are. Written out and read again, a <noscript> would
    // be read by other rules and could bring a refresh back.
    document.documentElement.replaceWith(document.adoptNode(page.documentElement))
  }
}
