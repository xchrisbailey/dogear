# Dogear

Native iPhone and iPad app for reading ebooks and listening to audiobooks from a self-hosted Grimmory server, with offline downloads and progress that stays in step with Grimmory's web reader.

## Library

**Server**:
The Grimmory instance Dogear is signed in to, reached by an address the user enters.
_Avoid_: Backend, instance, host

**Book**:
One title in the Grimmory library. A Book can hold several Book files, such as an EPUB and an audiobook of the same title, and appears once in Dogear's library.
_Avoid_: Title, item, entry

**Book file**:
One readable or listenable file belonging to a Book: an EPUB, a PDF, a MOBI, AZW3 or FB2, or an audiobook (single M4B or a folder of tracks).
_Avoid_: Edition, asset

**Format**:
The kind of a Book file: EPUB, PDF, MOBI, AZW3, FB2, or audiobook. MOBI, AZW3 and FB2 open in the EPUB reader, converted to an EPUB on the device when opened (ADR 0005), and their Positions are EPUB Positions.

**Track**:
One audio file within a folder audiobook.
_Avoid_: Part, segment

**Chapter**:
A named point inside an audiobook's audio (embedded in an M4B) or a section of an ebook.

**Download**:
A Book file stored on the device so it can be read or played without reaching the Server.
_Avoid_: Offline copy, cache

**Player skin**:
How the audiobook player is drawn: the pocket tape player, the hi-fi deck, the turntable or the valve radio. Every skin has the same controls; the listener picks one in Settings.
_Avoid_: Theme (a later, app-wide look)

**Fold**:
The crease across iPhone Duo's inner screen, which the system reports as a division region. Up and down when the phone opens like a book, across when the open phone is turned to portrait or stood partly open like a laptop. Layouts keep controls off it.
_Avoid_: Hinge (the mechanism and its angle), seam (the test seams)

## Progress

**Position**:
Where the user is in one Book file. For an ebook, a spot in the text; for an audiobook, a Track and time within it. Shown as "progress" in the UI.
_Avoid_: Progress (in code and docs), locator, bookmark, spot

**Shared position**:
The Position Grimmory stores for its web reader and app clients, which Dogear reads and writes. KOReader and Kobo progress are separate and not Shared positions.
_Avoid_: Server progress, sync progress

**Outbox**:
Positions recorded on the device that have not yet been accepted by the Server.
_Avoid_: Queue, pending sync, backlog

**Reading status**:
Grimmory's per-Book state of the reader's relationship with a Book, such as Unread, Reading or Read. It covers listening too; the UI says "listened" where that reads better. The Server sets it from Positions and the user can set it by hand.
_Avoid_: Read state, finished flag, completion

**Queued mark**:
A mark made on the device that the Server hasn't accepted yet: the reader set a Book finished or unread, and Dogear holds it until the Server can take it. At most one per Book, and a Position recorded after it cancels it, as the Server would take that save in after the mark.
_Avoid_: Pending mark, offline mark, mark queue

**Stale entry**:
An Outbox entry recorded earlier than the Shared position the Server already holds; it is discarded rather than pushed.

## Integrations

**Hardcover**:
The external reading log where progress and reading status are recorded. Dogear never talks to it directly; the Server does.
