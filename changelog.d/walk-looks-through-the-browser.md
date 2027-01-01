### Added

- A patch's walk can look at web pages in MASC's own browser. Give it the tool `browser_look` and list the hosts it may open in `sites`. It opens an address in a tab of its own, reads the page with the addresses of its links, and closes the tab. It cannot press or type. An address outside `sites` is not opened. When a page leads outside them, by a redirect or by itself, MASC's browser does not send that request, and the model learns the host and nothing else. A frame in a page is named by its address and not read. The walk's record keeps addresses without their query.
- MASC's own browser may be signed in to those sites, so the answer of such a walk goes to the inbox of its own Keeper and nowhere else. A patch that sends it to another place, or that lists no site, is refused.
- `runtime` in `[[walks]]` names the model order a walk runs on. Without it the walk runs on that of its Keeper, as before.
- `patch_walks.browser_max_concurrent` (default 2) is how many walks look through the browser at once. They are counted apart from `patch_walks.max_concurrent`.
- The patch template `browser-errand`: a post on the `browser-errand` board is looked up on the sites you list, and the Keeper you seat gets the answer.

### Changed

- The answer of a walk that looked or searched now tells its Keeper which sites it had read, when its cable goes straight to the inbox. After another walk or a panel the sites are not named. An `[[outside_text]]` rule whose `writers` name `web` asks after such an answer as it does after a page the Keeper read itself. It used to ask only when `writers` named `unknown`.

### Upgrade notes

- Before you go back to an older MASC, take `browser_look`, `sites` and `runtime` out of your patches, and `patch_walks.browser_max_concurrent` out of `runtime.toml`. An older one does not read a patch file or a `runtime.toml` that has them. Let each Keeper take the walk answers that wait in its queue first, whatever tools the walk had, and then finish one more thing that is not a walk answer, such as a short chat. The queue keeps the last thing that it finished. An older MASC cannot read a walk answer there, and it then starts only with `--accept-store-quarantine`, which moves that Keeper's queue aside.
