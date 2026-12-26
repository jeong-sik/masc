### Fixed

- Dashboard: a decision in the Inbox holds only its own request. One that got no answer from the server locked every other approval, question and Gate request until the page was reloaded.
- Dashboard: a decision that gets no answer is given up after 30 seconds, in the Inbox, on the line under the top bar and on the connector screens. The screen says that the result is not known, because the server may have taken it. The line under the top bar and the chat look at the list of requests once more then: one that was taken goes away, and one that is still there can be decided again.
