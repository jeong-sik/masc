### Fixed

- Dashboard: a chat opened while its Keeper is answering shows the answer from its first word. It began with the word that came next. After a gap in the connection the chat also draws what was said meanwhile, and an attempt that the runtime gave up leaves the answer.
- Dashboard: an answer goes on after its browser tab was hidden or its window covered. It stood still until the turn ended. When the server does not answer at once, the chat asks again for about half a minute.
- Dashboard: a side question (`/btw`) that is asked again after the connection broke goes out as the same request, so the Keeper answers it once. It went out as a new one, and the Keeper could run it twice.
