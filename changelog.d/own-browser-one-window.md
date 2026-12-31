### Changed

- MASC's own browser (`masc-browser`) now keeps the pages of all Keepers in one
  window, where it gave each page a window of its own. Each Keeper has a tab group
  with its name. A Keeper that works does not change the tab you look at. The page
  of a Keeper is told that it is in front and has the focus even while another tab
  covers it, so a site may count what the Keeper opens as read, as it already did
  after the Keeper's first click. This ends when the page is left to you. Closing
  the window closes the pages of all Keepers. On Linux a page behind another tab may
  be drawn only once a second, so a click there can take a second longer.
