# Moderation UI

The moderation page is served in `/moderation`. It is not linked from anywhere; someone must login
normally in a web browser and type it in the address bar. Only accounts that have been granted
moderator status can access it; others get 404 or get redirected to the login page. The moderation
page should not follow the style of the rest of the application and should be desktop-focused.

Access is granted by a new table with a user FK.

The UI should allow the moderator to explore and apply actions to all data; posts, chat messages
etc. Moderator-related flows need, like reviewing open reports should be built on top of that.

## List of users

I should be able to search/filter by handle or email etc, sort by join date etc and click on a user
to open their details.

## List of posts

I should be able to search filter by text, language, NSFW status etc, sort by creation date,
interested count etc and click on a post to open its details.

## List of chats (threads)

Equivalent filters/sorting options, clicking on one gets me to its details.

## List of report cycles

Filters/sorting options, links to relevant objects.

Actions: dismiss, send warning email to author of offending object, close/delete offending object,
suspend/ban author of offending object, reply to reporters. Moderator should be able to combine
actions.

## User details

- Timeline. What the user did, order by when they did it. Each timeline entry has links to relevant
  objects

- List of posts authored

- List of posts user expressed interest to

- List of chats

- Actions: send warning email, suspend for X day, ban

## Post details

- Timeline. Who interacted with the post and when: expressed interest, opened chat, created group
  chat, changed NSFW tag, closed etc. Each timeline entry has links to relevant objects

- List of users who expressed interest

- List of chats

- Actions: send warning email to author, close/delete post, suspend/ban author

## Chat details

- List of messages, annotated with whether they've been reported and by whom (clickable handles)

- Action dropdown on each message: delete/hide, send warning email to author, suspend/ban author

## Report cycle details

Essentially it's a "post details" screen or a "chat details" screen with the offending message
highlighted with a banner at the top showing details of the report cycle. If the page is linked to
a report cycle, the available actions are enhanced with report-related actions: dismiss report(s),
reply to reporter(s) etc.
