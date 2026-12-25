### Fixed

- Grep no longer lets one very long line hide the matches in other files. When
  it leaves matches out, the last entry says that at least that many lines are
  missing.
- Execute on a microVM or SSH sandbox now stores the command's whole output.
  Before, output longer than about 8 MB lost its middle and nothing said so,
  so counts and searches over the stored result were wrong.
- The host's file list, Git status and blame no longer show a shortened answer
  as complete when git prints more than about 8 MB. They answer with an error,
  and blame, log and diff also name the git command.
