### Fixed

- `/ctl up Foo` in the terminal said "keeper name is required" although a name was given. Now it says that the name must be lowercase and has a capital letter. A settings request over the API that names such a Keeper gives the same reason.
- A PDF that a program sent to a Keeper with `POST /api/v1/keepers/chat/stream` and `"type": "image"` was taken for a picture, so the Keeper never read it. The media type now decides when it names a picture, a recording or a document that the server knows.

### Upgrade notes

- A program that sends a picture or a recording to that address as a `document`, under a media type the server does not know, such as `image/heic` or `audio/aac`, has to send it as `image` or `audio`. The server took such a file before and refuses it now.
