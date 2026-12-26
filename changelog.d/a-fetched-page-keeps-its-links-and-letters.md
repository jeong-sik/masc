### Fixed

- WebFetch writes a link to another page with its whole address. Before, a link that the page wrote from its own address, as most sites do, came back as words alone, so a Keeper had to guess where the next page was.
- WebFetch reads a page in the encoding that the server or the page names: EUC-KR, GBK, Big5, Shift_JIS, UTF-16 or one of one byte a letter, such as windows-1252, besides UTF-8. Before, the Korean, Chinese or Japanese on such a page came back as `�` in an answer that said it had succeeded. A page in another encoding now fails, and the answer names the encoding.
