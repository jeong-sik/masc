(** Retain full machine-live payloads as packet artifacts, leaving only digest
    references in model-visible row fields. No filesystem or host dependency. *)

(** A worker's screen as PNG file bytes. [of_png] reads the size from the
    PNG header and refuses bytes that are not a complete PNG file. *)
module Screen : sig
  type t = private { width : int; height : int; png : string }
  val of_png : string -> (t, string) result
end

(** The [screen] field of a retained [machine_live] payload:
    [{"format": "png", "width": w, "height": h, "png": {"uri": ..., "sha256": ...}}].
    The size and format stay in this JSON; [png] names the retained blob
    [lane-png:<sha256>], which holds only the PNG file (#49804). *)
module Screen_reference : sig
  type t = { width : int; height : int; uri : string; sha256 : string }
  val to_json : t -> Yojson.Safe.t
  val of_json : Yojson.Safe.t -> (t, string) result
  (** Exactly the four fields above, a positive size and a non-empty
      reference. Any other shape is an error. *)
end

val encode : screen:Screen.t option -> Yojson.Safe.t -> (Yojson.Safe.t, string) result
(** [screen] becomes an [image/png] artifact declared as evidence of the row
    that carries [machine_live], and [machine_live.screen] its
    {!Screen_reference}. A screen without such a row, or a [machine_live]
    that already has a [screen], is an error. *)
