(** What a patch walk sees when it opens an address (RFC
    a-walk-looks-through-the-browser). A look opens one address, reads the page
    and closes it. It presses nothing and types nothing. *)

(** A page as the browser gave it. *)
type page =
  { url : string  (** Where the page was when it was read. *)
  ; title : string
  ; text : string
      (** The page's text, with the addresses of its links. It is of the
          document at [url] alone: a frame in it is named by its address. *)
  ; truncated : bool  (** The page has more text than [text]. *)
  }

(** Why the browser gave no page. *)
type failure =
  | No_browser of string  (** MASC's own browser cannot be used now. *)
  | Not_loaded of string  (** The browser did not open or read the page. *)

type outcome =
  | Seen of page
  | Not_listed  (** The address is not on a site the walk names. It was not opened. *)
  | Left_the_sites of Url_host.t
      (** The page went on to this host, which is not one of them. The request
          to it has left; nothing of the page is given. The rest of the address
          is left out: a sign-in writes codes into it. *)
  | Failed of failure

val look :
  sites:Url_host.t list -> (string -> (page, failure) result) -> string -> outcome
(** Opens an address with the given browser. The address is compared with
    [sites] before anything is sent, and the one the page came to is compared
    after. *)

(** The browser of one run of a walk. *)
type session =
  { browse : string -> (page, failure) result
      (** Opens an address in a page of its own, waits until the page is at
          rest, reads it and closes it. Several may run at once. *)
  ; finish : unit -> unit
      (** Closes what the run opened and takes its worker away. A run that
          opened nothing closes nothing, not even what an earlier server left
          under its name. *)
  }

val session : config:Workspace.config -> keeper:string -> space:string -> session
(** A session in MASC's own browser, never in another one: its task space
    [space] is opened by the first look, for the operator Keeper [keeper]. That
    look takes over a space of this name that an earlier server left, so its
    pages are closed too. *)
