(** A source that a presenter cites, as the station finds it. Whoever judges the
    script compares it with this text, not with the presenter's account. *)

val read :
  net:Eio_context.eio_net -> clock:_ Eio.Time.clock -> domain_mgr:_ Eio.Domain_manager.t -> string ->
  (Page_text.page, string) result
(** What the page at this address says now. Only a public [https] address is
    asked ({!Radio_outside_address}). [Error] tells the presenter why there is
    no text. The page is read on a domain of its own. There is a limit for its
    size and for the wait for its server, not for the reading. *)

val of_reply : Radio_outside_address.arrived -> (Page_text.page, string) result
(** The text is valid UTF-8 and not blank. *)
