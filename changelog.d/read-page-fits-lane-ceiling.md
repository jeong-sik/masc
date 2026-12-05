### Fixed

- The Keeper `Read` tool returns the largest page whose serialized result fits the inline ceiling of the lane that runs the call, up to its 20,000 B byte budget. On a 16,384 B lane every full page used to be stored as a blob with a 4 KB preview, so the model saw about a fifth of the lines it asked for; it now gets a shorter page with `truncated` and `next_offset` set. Lanes with a wider ceiling return the same page as before. No argument or result field changes.
