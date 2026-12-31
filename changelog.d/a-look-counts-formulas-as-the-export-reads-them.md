### Fixed

- `look` of `keeper_artifact_draft` no longer fails on a page whose formulas are written as `masc-formula`, without `data-`. The Excel export reads those too, so the count of unread formulas went below zero.
