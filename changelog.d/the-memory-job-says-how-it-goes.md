### Changed

- Dashboard: the list of how each Keeper's memory job stands has the name the Models screen gives the job, says each state in words, and starts with the Keepers that wait for a person. It offers only the acts the server would do now; it used to offer to resume every Keeper, healthy ones too. It has a screen of its own at `#/knowledge/memory?section=writers`, and the shared memory says when the job fails for a Keeper.
- Dashboard: a Keeper's Memory tab offers the same acts as that list, and only those the server would take now. It asked for the hash of the memory digest where the server wants the hash of the memory file. The form in the debug panel is gone, and a link to the list takes its place.

### Fixed

- Dashboard: an act on a Keeper's memory that left it stopped again was announced as done, and a refused one said only "HTTP 409". Both now say why.
