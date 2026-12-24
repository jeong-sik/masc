(** The order in which masc's TLS clients and servers name their ciphers. *)

val preferred : Tls.Ciphersuite.ciphersuite list
(** [Tls.Config.Ciphers.default] with the ChaCha20-Poly1305 suites first. No
    suite is added or left out, so a peer that takes only AES still connects.

    A connection makes four AEAD keys on the fiber that opens it. On a
    processor where mirage-crypto has no AES instructions to use (arm64), one
    AES-GCM key costs 0.9 ms, nearly all of it the GHASH table, and a
    ChaCha20-Poly1305 key costs under a microsecond; a record opens in half the
    time too. On x86-64 mirage-crypto does use the AES instructions, and there
    this order gives up that speed on long bodies. *)
