### Upgrade notes

- A Slack post by `keeper_surface_post` that does not fit one message is refused. One message holds 12,000 characters. If your instructions or schedules have a Keeper post long reports to Slack, have it shorten them, or attach the whole text as a file with `attachment_ids`. Posts that already wait for an approval go out as before.
- `keeper_analyze_image` takes no `media_type` any more, and a call that sends one is refused. Take it out of the instructions you give your Keepers. The format is read from the image itself.
- A program that reads the marker of a cut web page finds other names in it: `total_bytes`, `kept_head_bytes` and `kept_tail_bytes`. `kept_head` and `kept_tail` are gone. `total_chars`, `content_chars` and `page_content_chars` count characters now, not bytes.
- If you go back to an older version, the Librarian of a Keeper can stop there. That version cannot read a last log line that holds `refused_by_world_memory` or `too_many_promotions`. Choose `adopt` for that Keeper in the Memory tab, or update again.

### Fixed

- A Slack post longer than one message no longer loses its end while the Keeper hears that it was posted. It is refused before it waits for an approval, and the refusal says what to do. A long question that masc posts by itself shows the part that fits and says that the rest is on the dashboard.
- One promotion that World Memory refuses no longer takes the other promotions of the same Librarian answer with it.
- A picture whose address is longer than Slack allows no longer goes out as a picture. Slack can refuse a message with such a picture as a whole, its text too. The picture stays a link, or a line says that it was left out.
- `maxChars` of `masc_web_fetch` and `contentMaxChars` of `masc_web_search` count characters. They counted bytes, so a Korean page came back at about a third of the length asked for. The reason of a group check was cut in the same way.
- A web page, or a search with page texts, that is larger than one tool result comes back as the widest part that fits. A Keeper saw only 4 KB of it, from its start and its end.
- A model that reads an image for a Keeper, as `keeper_analyze_image` has it do, is told the format of the bytes. A JPEG that a call or a sender had named a PNG went to it as a PNG.

### Changed

- The Librarian can promote what World Memory takes: a claim of up to 2,048 bytes (512 before), a scope of up to 128 bytes (64 before), and up to 16 facets of 64 bytes (8 of 48 before). Its prompt states these limits. Its log says `refused_by_world_memory` with the reason, or `too_many_promotions`. Both were `promotion_refused`.
- Slack text that masc cuts fits whether Slack counts an emoji as one character or as two. A long reply with many emoji goes on in the next message a little earlier.
- An image that masc stores for a Keeper is judged by its bytes and not by the type its sender declared. A good image with a wrong type is taken, and one that is not a PNG, JPEG, GIF or WebP is refused.

### Internal

- Discord, Slack, the TUI, World Memory and a Keeper's memory index count and cut characters with the same functions.
