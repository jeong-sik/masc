### Fixed

- After an upgrade, the files of a Keeper that had been idle open again in the
  dashboard. Its Apple VM still ran the previous build and the views showed an
  error until the Keeper used its workspace. Now the first view starts a new VM
  on the same workspace and then shows the files. That first view takes a few
  seconds longer.
