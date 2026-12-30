(** The shared-link view of a page that carries scripts.

    A fixed document without an origin shows the page still, with the button
    that starts it. The page is the [srcdoc] of a frame that runs no script;
    starting it moves it to the frame of {!Server_page_frame.shared_path}. The
    page itself never runs in this document, which is why its text is only ever
    an attribute here. *)

val respond : title:string -> page:string -> Http_reqd.t -> unit
