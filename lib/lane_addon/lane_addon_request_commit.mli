(** Bringing one kept judgment to the Task or the Goal it is about.

    Other people change a Task and a Goal too, and a host can stop between the
    call and the record. So the record says what is about to be changed, the
    domain is read before the call and after it, and only what it showed ends
    the change. What a look means is proven ([proofs/request_progress]). *)

type 'error waiting =
  | Not_read of string  (** The domain could not be read, so how the change stands is not known. *)
  | Not_applied of 'error  (** The call was refused, and the domain stands where the change starts. *)
  | Not_shown  (** The call answered that it applied, and the domain does not show it. *)

type 'error ending =
  | Settled  (** The domain showed the change. *)
  | Superseded of
      { commit : Lane_addon_request_progress.commit
      ; observed : Yojson.Safe.t
      }
      (** The domain showed a third state: somebody else changed it, before this
          judgment was applied or after. The judgment is not applied again. *)
  | Waiting of 'error waiting  (** The change is still owed. Settling the record again goes on with it. *)
  | Another_change
      (** The record is about to make, or made, another change than the one its
          judgment asks for. Nothing was read, applied or saved. *)
  | Not_judged  (** The record holds no judgment to apply. *)

val settle
  :  progress:('record -> Lane_addon_request_progress.t)
  -> save:('record -> Lane_addon_request_progress.event -> ('record, 'stop) result)
  -> change:Lane_addon_request_progress.change
  -> observe:(Lane_addon_request_progress.change -> (Yojson.Safe.t, string) result)
  -> apply:(Lane_addon_request_progress.change -> (unit, 'error) result)
  -> told:('error -> string)
  -> 'record
  -> ('record * 'error ending, 'stop) result
(** One pass. [change] is the change that the record's judgment asks for: the
    state it was judged in and the state it leads to. The record keeps it
    before the first look, in the form that JSON is kept in, and [observe] and
    [apply] are handed that kept change. [observe] answers with the change's
    own [before] or [after] where the domain stands there, and with what it
    found where it stands elsewhere.

    A record that already ended is told as it ended, without a look. A look
    that cannot be taken adds nothing to a record that already says that the
    call may have been made. [told] writes a refused call into the record; it
    decides nothing.

    [save] keeps one fact and returns the record with it. Its error ends the
    pass, and the next pass goes on from what was kept. *)
