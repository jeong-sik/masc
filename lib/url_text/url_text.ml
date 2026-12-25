(* uri 4.4.0 first tries a host as an IPv4 address and gives each run of
   digits to [int_of_string]. That [Failure] is the one exception it lets
   out. *)
let read text =
  match Uri.of_string text with
  | uri -> Some uri
  | exception Failure _ -> None
;;
