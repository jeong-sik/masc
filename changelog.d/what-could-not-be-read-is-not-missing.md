### Fixed

- A wiki page whose file cannot be opened is now listed with the reason in the
  wiki list, `index.md` and the `masc://wiki` resources, and a search names
  the pages it could not check. Before, such a page disappeared and reading it
  answered "Resource not found".
- A wiki page or published artifact that cannot be read keeps its entry in the
  World Memory index, and a folder that does not list leaves the index as it
  was. Before, such entries were deleted as if the files were gone.
- New activity events are numbered above the stored ones when the counter file
  is lost or garbled; before, numbering restarted at 1 and the activity feed
  hid new events below the old ones. When the counter file is there but cannot
  be read, the event is not stored and the log names the file and the reason.
