# Ratings, reviews and optional connections

The spec for the critics shelf and for the accounts Churn can use but never needs.

## What people see

**Critics**, a shelf on every movie and show page, above the cast. Its heading carries the
Rotten Tomatoes score; each card is one short excerpt with the critic and publication, and opens
the full review.

- The **tomato** (critics) leads. The **popcorn** (audience) joins it only when the two are
  **20 or more points apart**, with a few words saying which side liked it more.
- Opening the heading shows both scores, what they mean, Metacritic if known, and every excerpt.
- No score and no excerpts: no shelf. Nothing says "not rated".
- It is on previews too, where someone is deciding whether to download.

**Where to go next**, under "More Like This" on a movie: made by Claude only when someone
asks, never in advance, and kept so asking again is free. Films in the same series are left out.

## Where it comes from

| What | Without an account | With MDBList |
| --- | --- | --- |
| Critics' score, Metacritic | movies, from Radarr's metadata | movies and shows |
| Audience score | no | yes |
| Excerpts | quotations in the film's Wikipedia article, linked to the review | also critics from Rotten Tomatoes, linked to its reviews page |

Only the ids of titles are sent, never who watched what. Claude is sent a film's title and year.

## Optional connections

**Extras**: one short list, the same in every app's Settings and on the web. A row says only what it
adds and whether it's On or Off. Opening it shows one thing to do: paste a key, or once connected,
change or disconnect it, with one line on cost and what is sent. Nothing in setup mentions extras,
and nothing is missing without them. (A first version put four open forms on one page; it was too
much.)

| Connection | Adds | How |
| --- | --- | --- |
| MDBList | audience scores, more reviews, ratings for shows | sign in with a code, or paste a free key |
| TMDB | everything an actor or director made | paste a free key |
| Claude | where to go next, with reasons | paste an API key; **off until switched on**, with a monthly spending limit |
| Home Assistant | opening Churn on an Apple TV | on the web, where its sign-in needs a browser |

- The server keeps the credentials, 0600, and never sends one to a client. Connect once and every
  app has it.
- Only an administrator can change them: in the dashboard, or in the iPhone, iPad or Mac app.
  **An Apple TV never can**, because anyone in the room can use it. It says
  where to change them.
- **Claude is the only one that costs money**, and says so. It needs an API key: Anthropic doesn't let
  other apps sign in with a Claude subscription without its approval. Max, Ultra and Team plans
  include monthly API credit, which the subscriber claims on claude.ai (checked 2026-12-25).
- Signing in to MDBList needs a client ID for Churn, registered once with MDBList
  (`CHURN_MDBLIST_CLIENT_ID`). Until there is one, only pasting a key is offered.

## Introductions

One quiet line on a title page, at most one at a time: "Add ratings and reviews", then "Add
recommendations". It opens that connection. It appears only for an administrator, only after
someone in the household has finished something, and its ✕ hides it on every device.
Never on the Apple TV, never a badge, sheet or notification.
