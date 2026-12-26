### Added

- Dashboard: a person can correct the text of a Keeper's memory with **고치기** in **Keepers → Memory**. The Keeper reads the corrected text from its next turn, and its log keeps the old one. The form names the derived memories that leave with the old text.
- `POST /api/v1/keepers/:name/memory/corrections` replaces the text of one ordinary memory. A request whose answer was lost can be sent again without a second write.
