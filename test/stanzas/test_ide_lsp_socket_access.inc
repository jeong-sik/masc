; The IDE's language server socket over the production route: once the session
; that opened it has ended, the client's next message closes it, and so do
; the next frame the server would send and the clock of a quiet socket.

(test
 (name test_ide_lsp_socket_access)
 (modules test_ide_lsp_socket_access)
 (libraries masc_test_deps eio.mock gluten ws-direct-core))
