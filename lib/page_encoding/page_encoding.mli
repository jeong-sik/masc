(** The text of a web page, whatever encoding its bytes are in.

    A page is UTF-8 unless it says otherwise. An older Korean page is EUC-KR,
    and its Korean read as UTF-8 is nothing but U+FFFD.

    The encodings read here are UTF-8, UTF-16, EUC-KR, GBK, Big5, Shift_JIS and
    those of one byte a letter, under all the names that the Encoding Standard
    (https://encoding.spec.whatwg.org/) has for them. As there, [gb2312] is GBK
    and [iso-8859-1] is windows-1252. [gb18030] is read as GBK, without the rare
    letters that it writes in four bytes. *)

val read_markup : content_type:string option -> string -> (string, string) result
(** The text of an HTML or XML page, in UTF-8. What names its encoding is, in
    this order, a byte order mark, the server's [content_type], and the page
    itself: [<meta charset="EUC-KR">], [<meta http-equiv="Content-Type">] or
    [<?xml encoding="EUC-KR"?>].

    U+FFFD is in the place of bytes that are no letter. A page that is UTF-8
    comes back as it is, without its byte order mark.

    [Error name] is a page that names an encoding not read here, unless its
    bytes are UTF-8 after all. *)

val read_text : content_type:string option -> string -> (string, string) result
(** The same for any other text. It has no place of its own to name an encoding
    in, so what looks like one is part of the text. *)
