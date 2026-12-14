# Grimmory Reading status: values, where it's read, how it's set

Research for [#62](https://github.com/xchrisbailey/dogear/issues/62) (map [#61](https://github.com/xchrisbailey/dogear/issues/61)). Checked only against the Grimmory v3.5.0 source (tag `v3.5.0`, `402e89b`), not on a live Server. Paths use the same layout as `grimmory-api.md`: Java under `backend/src/main/java/org/booklore/`, frontend under `frontend/src/app/`.

## Gotchas

1. **A later progress save replaces any status you set by hand.** `PUT app/books/{id}/progress` always works the status out again from the save's percent: ≥ 99.5 gives `READ`, > 0.1 gives `READING`. The only status it keeps is one that would otherwise drop to `UNREAD` (`service/progress/ReadingProgressService.java` `calculateReadStatus` L432–458, applied L256–267). So `READ`, `ABANDONED`, `WONT_READ`, `PAUSED`, `PARTIALLY_READ` and `RE_READING` all turn into `READING` on the next save between 0.1 and 99.5 %, and that includes a save Dogear flushes from the Outbox after a mark.
2. **Setting a status leaves progress alone.** A Book marked `READ` keeps its 40 %, its Positions and its `lastReadTime`. A Book marked `UNREAD` keeps its Positions too, and the next save above 0.1 % makes it `READING` again.
3. **Status changes are stamped with server time, and the app API never shows that time.** `readStatusModifiedTime` and `dateFinished` are missing from every `app/*` DTO, so a newest-wins check like ADR 0002's can't be done for status.
4. **No status (`null` or `UNSET`) ≠ `UNREAD`.** A Book with no progress row, or one cleared by reset-progress (`readStatus = NULL`), has no `readStatus` in app JSON. The `status=` filter treats "no row" as `UNSET` but matches a row whose status is `NULL` under no value at all (see Filter). The web app shows a missing status as `UNREAD` (`features/book/service/app-books-api.service.ts` `summaryToReadStatus` L313).

## Values (`model/enums/ReadStatus.java`)

`UNREAD, READING, RE_READING, READ, PARTIALLY_READ, PAUSED, WONT_READ, ABANDONED, UNSET`, stored per user per Book as a string (`UserBookProgressEntity.readStatus` L85–87 `@Enumerated(STRING)`, plus `readStatusModifiedTime` L105, `dateFinished` L90, `lastReadTime` L31).

| Value | What sets it automatically |
|---|---|
| `UNREAD` | A progress save at ≤ 0.1 % when the status is `null`, `UNSET` or `UNREAD`. A KOReader push < 0.25 %, unconditionally (`service/koreader/KoreaderService.java` `updateReadStatus` L215–228). A Kobo push below the reading threshold (default 1 %). |
| `READING` | A progress save at > 0.1 % and < 99.5 %. KOReader ≥ 0.25 %. Kobo ≥ its reading threshold (`service/kobo/KoboReadingStateService.java` `deriveStatusFromProgress` L564–575, defaults 1 / 99, configurable per user). |
| `READ` | A progress save ≥ 99.5 % (also sets `dateFinished` if it's null). KOReader ≥ 99.5 % (always overwrites `dateFinished`). Kobo ≥ its finished threshold. |
| `RE_READING`, `PARTIALLY_READ`, `PAUSED`, `WONT_READ`, `ABANDONED` | Only by hand. |
| `UNSET` | Only by hand (it's one of the web picker's options). The filter and counts also treat "no progress row" as `UNSET`. |

- Thresholds: `READING_THRESHOLD = 0.1f`, `COMPLETED_THRESHOLD = 99.5f` (`ReadingProgressService` L40–41). Hardcover marks a Book finished at ≥ 99 % (`service/hardcover/HardcoverSyncService.java` L121).
- KOReader pushes overwrite any status that was set by hand. Kobo pushes keep one while it's waiting to go out to the Kobo (`shouldPreserveCurrentStatus` L548–562).
- How Grimmory groups the values elsewhere:
  - Kobo: `READ` → Finished; `PARTIALLY_READ, READING, RE_READING, PAUSED` → Reading; `UNREAD, WONT_READ, ABANDONED, UNSET` → Ready to read (`service/kobo/KoboReadingStateBuilder.java` L168–177).
  - Continue lists: `READING, RE_READING` only (`repository/UserBookProgressRepository.java` L230, L251).
  - Stats and "finished" counts: `READ` only (`repository/ReadingSessionRepository.java` L169, L186, L298).
  - Web series browser: in progress = `READING, PARTIALLY_READ`; abandoned = `ABANDONED, WONT_READ`, a group of its own (`features/series-browser/components/series-browser/series-browser.component.ts` L213–232).

## Where it appears (no extra requests needed)

- `GET app/books` → `AppBookSummary.readStatus` (`app/dto/AppBookSummary.java` L23, `@JsonInclude(NON_NULL)`). It's mapped from the caller's progress row (`app/mapper/AppBookMapper.java` L26) and loaded in one batch per page (`app/service/AppBookService.java` `buildPageResponse` L1125–1139). **Dogear's Library refresh (`Core/Sources/DogearCore/Library.swift` L182) already receives it and only has to decode it.** It's absent when there's no row or the status is `NULL`. The same applies to `app/books/continue-*` and the magic-shelf pages.
- `GET app/books/{id}` → `AppBookDetail.readStatus` (`AppBookMapper` L71).
- `GET app/books/{id}/progress` → `AppBookProgressResponse.readStatus` (`AppBookMapper.toProgressResponse` L107). It's absent when nothing is stored (`app-progress-empty.json`). The fixtures only have `"READING"`.
- No app DTO has `dateFinished` or `readStatusModifiedTime`. The web `GET /api/v1/books/{id}` (`model/dto/Book.java` L33–34) has `readStatus` and `dateFinished`.
- `GET app/filter-options` → `readStatuses[{name, count}]` (`AppBookService.queryReadStatusCounts` L1203). It excludes `UNSET`, and books with no row are counted separately.

## Filter and sort on `GET app/books`

- `status=` repeatable, `@Size(max = 20)` (`app/dto/BookListRequest.java` L14). Case-insensitive, trimmed. An unknown value → **400** `"Invalid status values: [...]. Valid values: [...]"` (`app/specification/AppBookSpecification.java` `withReadStatuses` L319–384).
  - `UNSET` matches "no progress row OR status = `UNSET`". A row with `readStatus NULL` (left behind by reset-progress) matches no value; it's only reachable with `filterMode=not`.
  - `filterMode=not` → books with none of the listed values, books with no row included. So `status=READ&filterMode=not` gives "not finished". But **`filterMode` applies to every multi-value filter in the request** (`fileType`, `authors`, …; `AppBookService.buildSpecification` L827–1045), so it can't be combined with a positive `fileType` filter.
  - `and` behaves like `or`, because a Book has only one status.
- `sort=readStatus` (also `lastReadTime`, `dateFinished`, `personalRating`) sorts on `userBookProgress.readStatus` through a LEFT join limited to the caller (`AppBookService.getSortField` L1077, `withProgress(userId, true)` L1049–1053, `AppBookSpecification.withProgress` L175–190). Books with no row stay in the results. The column is a string, so the order is **alphabetical by name** (`ABANDONED, PARTIALLY_READ, PAUSED, READ, READING, RE_READING, UNREAD, UNSET, WONT_READ`), and where `NULL`s land depends on the database. Useless for grouping.
- Dogear already pages through the whole Library, so filtering on the device from the decoded `readStatus` avoids both the `filterMode` coupling and the `NULL` hole.

## Setting it

### App API (the one to use): `PUT /api/v1/app/books/{bookId}/status`
- Body `{"status": "READ"}`, any enum value, `@NotNull` (`app/dto/UpdateStatusRequest.java`). 200 with an empty body (`app/controller/AppBookController.java` L141–148). A missing status → 400 validation. A value that isn't in the enum fails Jackson deserialization (presumably 400; not checked live).
- Auth: the normal Bearer access JWT, the same one Dogear uses everywhere (there's no separate "app token"). No permission flag. Library access is checked (403 `FORBIDDEN` "Access denied to this book", 404 `BOOK_NOT_FOUND`), and a progress row is created if missing (`AppBookService.validateAccessAndGetProgress` L746–772).
- Effect (`AppBookService.updateReadStatus` L725–736): sets the status and `readStatusModifiedTime = now`. `READ` also sets `dateFinished = now` **only if it's null**. Other values **leave `dateFinished` as it was**, so a stale date survives unmarking.
- **Untouched**: progress columns, per-file Positions, `lastReadTime`, KOReader, Hardcover. The Continue lists change only because they filter on status: `READ` (or anything other than `READING`/`RE_READING`) drops the Book, and setting `READING` brings it back. The new status reaches a Kobo on its next sync (`UserBookProgressRepository` L52–55).

### Web API: `POST /api/v1/books/status`
- Body `{"bookIds": [..], "status": "READ"}` (`model/dto/request/ReadStatusUpdateRequest.java`; `controller/BookController.java` L306–311). Returns `[{bookId, readStatus, readStatusModifiedTime, dateFinished}]`, the only response that exposes the server's stamp.
- More than one id needs `CAN_BULK_RESET_BOOK_READ_STATUS` (`service/book/BookUpdateService.java` L61–75, L330–334). It checks that the Books exist but **not library access** (L336–340).
- Different side effect: `READ` **always overwrites** `dateFinished = now`, and every other status sets it to **null** (`UserBookProgressRepository.bulkUpdateReadStatus` L91–107). The value is parsed with `EnumUtils.getEnumIgnoreCase`, so an unknown value becomes `null`, which clears the status.
- The web metadata viewer offers all nine values, `UNSET` included (`features/metadata/component/book-metadata-center/metadata-viewer/metadata-viewer.component.ts` L449–458), and "Reset progress" is a separate action.

### "Start over": `POST /api/v1/books/reset-progress?type=BOOKLORE`
- Body is a JSON array of ids (max 500). One id needs no permission, more than one needs `CAN_BULK_RESET_BOOKLORE_READ_PROGRESS` (`ReadingProgressService.resetProgress` L280–293, `validateResetPermission` L476–486).
- It sets `readStatus = NULL` (**not `UNREAD`**), sets `readStatusModifiedTime = now`, nulls `lastReadTime`, `dateFinished` and the epub/pdf/cbx columns, and **deletes every per-file progress row**, audiobook Positions included (`UserBookProgressRepository.bulkResetBookloreProgress` L116–133, `performReset` L460–474).
- KOReader and Kobo columns survive, so `readProgress` (which prefers KOReader/Kobo) can still show a percent afterwards. There's no app-API equivalent.

## What setting UNREAD does to stored Positions

- Through the app API (or the web API): **nothing**. The Shared position, the per-file rows, `readProgress` and `lastReadTime` all stay, the Book leaves the Continue lists, and the next save above 0.1 % makes it `READING` again. On the device, Dogear's Positions and its ribbon would still show the old progress unless the spec decides otherwise.
- Only reset-progress clears Positions, and it leaves the status `NULL`.

## Offline marking: what makes it awkward

- **No client time anywhere.** `PUT …/status` takes no timestamp, and the server stamps `now`. The stamp is invisible to the app API, so Dogear can't tell whether the status changed elsewhere after an offline mark. The closest thing to ADR 0002: at flush, fetch `…/progress` and push the queued status only if the server's `readStatus` still equals the value Dogear saw when the user marked it (compare-and-set on the value).
- **Order matters.** If a queued Position and a queued mark go out in the wrong order, the Position save turns the mark back into `READING` (Gotcha 1). Flush Positions first, then the status. Even then, any later save between 0.1 and 99.5 % (Dogear, the web reader or KOReader) quietly undoes a manual `READ`.
- **`dateFinished` from the device.** `PUT …/progress` accepts a sibling `dateFinished` (`app/dto/UpdateProgressRequest.java` L27, allowed alone L31; applied in `ReadingProgressService` L268–270). But that save also stamps `lastReadTime = now` (L215), which moves the time ADR 0002's Stale entry check compares against. `PUT …/status` stamps `dateFinished` with server time instead. Neither is exposed back to the app.
- **Showing finished early.** A local Position crossing 99.5 % can be shown as finished straight away: the Server reaches the same `READ` on the push, using the same threshold. Kobo uses 99 % by default and Hardcover 99 %, which is close enough.
- **After a reset**, `GET …/progress` has no `lastReadTime` or `updatedAt`, so ADR 0002 marks nothing stale and any queued Outbox entry would push the old Position back up.