val ensure : receive:(Httpun.Request.t -> Http_reqd.t -> unit) -> (string, string) result
(** Return the loopback origin of the server's webhook-only listener.
    The owner domain binds it on the first start request. It lasts for the
    server switch and accepts deliveries only while a tunnel is active. *)
