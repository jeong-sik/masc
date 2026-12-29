(** One labelled chart for Slack posts, Markdown chart fences and history.
    Data points on the wire name their category. In [Axis] their values
    are in the order of [categories].
    https://docs.slack.dev/reference/block-kit/blocks/data-visualization-block/ *)

type number = [ `Int of int | `Float of float ]
type axis_kind = Bar | Area | Line
type plot =
  | Pie of (string * number) list
  | Axis of
      { kind : axis_kind
      ; categories : string list
      ; series : (string * number list) list
      ; x_label : string option
      ; y_label : string option
      }

val block : title:string -> plot -> (Yojson.Safe.t, string) result
(** Check a chart before constructing the Slack block. *)

val validate : path:string -> Yojson.Safe.t -> (unit, string) result
(** The same constraints for an authored Block Kit object. *)

val fence : Yojson.Safe.t -> string option
(** Read a chart in category order. A missing or ambiguous observation
    cannot be paired with another category. *)
