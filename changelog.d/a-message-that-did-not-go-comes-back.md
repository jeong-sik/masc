### Fixed

- A chat message the terminal client could not send can be taken back. `↑` in the empty composer, or `e` outside it, puts the message and its files back in front of what is written there. It could only be dismissed before, and its text was gone. Sent again unchanged it is the same request, so the server does not run it twice.
- The terminal client says at once that a message did not go when nothing listens on the server's address or the server is still starting. It used to say 「전송 확인 중」 and stay so.
- The terminal client asks again what became of a message whose stream broke: on every reconnect, when the chat is opened, and on `r`. It used to ask once, and a server that was away then left the message unconfirmed.
- The terminal client shows the whole reason why a message failed. It used to be cut to one row.
