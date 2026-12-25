(** The places at which the Korean weather service measures.

    Their coordinates are those of https://minwon.kma.go.kr/main/obvStn.do on
    2026-12-15. Number 251 is in the table of the cities but not in that list,
    so a listener can only pick it by its name. *)

type t = {
  number : int;
  name : string;
  at : (float * float) option;  (** Its latitude and longitude. *)
}

val find : int -> t option
