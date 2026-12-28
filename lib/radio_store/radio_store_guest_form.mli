(** Arguments of a single guest decision. Delivery identity comes
    from the host envelope, never just from the argument object. *)

type answer = private {
  words : string;
  callout : string option;
  aside : Radio_store_copy.aside option;
  share : bool;
  submit : bool;
  reflection : Radio_store_copy.reflection option;
}

type decision = Decline of string | Accept of answer

type t = private {
  id : string;
  delivery : (Radio_store_command.delivery * string) option;
  decision : decision;
}

val read : grant:string option -> Yojson.Safe.t -> (t, Radio_store_command.trouble) result
