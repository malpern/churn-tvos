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

**About this film**, on a movie's page below the ratings: one quiet line until someone presses it.
Then a sentence or two on why to watch it, three things to notice, and the films it **came from**
and **led to**. Anyone in the house can ask. It is written once, appears piece by piece as it is
written, and is there at once for whoever opens the page next. See "Notes about a film" below.

**What to notice**, in the player, for anyone who started a movie without reading its page. On Apple
TV it is a tab beside the film's information (swipe down); on iPhone, iPad, Mac and the web a small
button while the film is paused, gone when it plays on. It has only the things to notice: following
"came from" would mean leaving the film. If nobody has asked yet, it can be asked for there. It
isn't offered when there is nothing to show or ask for, for episodes, or in the web's Fire TV layout.

**Where to go next**, under "More Like This" on a movie: made by Claude only when someone
asks, never in advance, and kept so asking again is free. Films in the same series are left out.

## Where it comes from

| What | Without an account | With MDBList |
| --- | --- | --- |
| Critics' score, Metacritic | movies, from Radarr's metadata | movies and shows |
| Audience score | no | yes |
| Excerpts | quotations in the film's Wikipedia article, linked to the review | also critics from Rotten Tomatoes, linked to its reviews page |

Only the ids of titles are sent, never who watched what. Claude is sent a film's title and year for
where to go next, and its Wikipedia article for the notes. Nothing from TMDB is sent to it.

## Notes about a film

- **Source:** the film's English Wikipedia article, found through Wikidata by the film's id, without
  its plot, cast, ending or awards sections. Too short an article, and Churn says too little has
  been written, without asking Claude.
- **Checked before anyone sees it:** Claude copies the words in the article that each statement rests
  on. The server drops a statement whose words aren't there. For came from and led to, those words
  must name the other film, it must exist, and it can't be in the same series.
  The check shows that the source says something, not that Claude read it well, so the credit
  says it can be wrong.
- **Spoilers:** the plot section is never sent and Claude is told to give nothing away. Samples for
  twelve films (2026-12-26), among them The Sixth Sense, Psycho, Fight Club and The Usual Suspects, gave nothing away.
- **Time and cost:** 9 to 26 seconds in all, with the first words sooner, and about 2 to 5 cents a
  film at list prices, estimated from those samples. It counts toward the monthly limit.
- **How it arrives:** `POST /title-notes/:id` starts it and answers at once; `GET` returns what is
  finished so far, so leaving the page loses nothing and two people asking pay once.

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
| Claude | an introduction to a film, and where to go next, with reasons | paste an API key; **off until switched on**, with a monthly spending limit |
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
