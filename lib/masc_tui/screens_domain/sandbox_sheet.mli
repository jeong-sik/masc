(** What the sandbox inspector says on each line. *)

open Masc_tui_core
open Masc_tui_store

type tone =
  | Plain
  | Toned of Theme.status_token
  | Bold of Theme.status_token

type gauge = {
  cells : int;
  ratio : float;
}
(** A bar at the right end, drawn when the value leaves room for it. *)

type line =
  | Blank
  | Divider of Say.t
  | Fact of { key : Say.t; value : string; tone : tone; gauge : gauge option }
  | Counts of { key : Say.t; counts : (string * int * Theme.status_token) list }

val line :
  lang:Say.lang -> now_unix:float -> retained:bool -> Sandbox_inspection.row -> line
(** [retained] is an answer kept from an earlier read. A round trip it measured
    does not say that the host is reachable now. *)
