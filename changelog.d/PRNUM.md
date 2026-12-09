### Exempt

- Test only: the lane Add-on action test that counts Inspect (`lane_addons`) announcements opens and closes its window when every commit has announced, not when `observation_seq` is visible, because a commit's announcement is published after the inventory refresh it triggers and that refresh yields to file I/O; no behavior change (#PRNUM).
