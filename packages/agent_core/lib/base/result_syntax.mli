(** Result monadic binding operators.

    Open this module in files that use [let*] and [let+] for
    {!Result}-based computation chains. Also provides {!Let_syntax}
    for [ppx_let] ([let%bind], [let%map]) support.

    {2 Usage}

    {[
    open Result_syntax

    let compute x =
      let* a = parse x in
      let* b = validate a in
      let+ c = transform b in
      Ok c
    ]}

    @since 0.187.7
    @stability Stable *)

include module type of Result.Syntax

(** ppx_let integration module.

    Callers enabling [ppx_let] can [open Result_syntax] to bring
    [Let_syntax.bind], [map], [return], and [both] into scope for expansion. *)
module Let_syntax : sig
  val return : 'a -> ('a, 'e) result
  val bind : ('a, 'e) result -> f:('a -> ('b, 'e) result) -> ('b, 'e) result
  val map : ('a, 'e) result -> f:('a -> 'b) -> ('b, 'e) result
  val both : ('a, 'e) result -> ('b, 'e) result -> ('a * 'b, 'e) result
end
