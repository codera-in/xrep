# XRep to-do

## Next up

### Fit X's ranking update (December 2026)
Done on 2026-12-15:
- read a post for 8-20 s before replying;
- skip posts under 5 minutes old ("fast reply spam");
- Max followers 25K → 10K ("llm slop" under large accounts);
- check-in reworded with no asks, and its daily rewording forbids engagement bait.

Still to do:
- **Mutuals first.** A reply between accounts that follow each other is worth 20 points; a plain
  reply is worth 5. Give auto-replies to mutuals' original posts first. XRep can't tell mutuals
  apart yet. Needs a mock if the popup shows a "mutual" tag.
- **Quotable daily drafts.** A quote (7) now beats a reply (5). Steer daily drafts towards a
  clear take plus a real number.
- **Varied Handshake intros.** X's copy-paste check catches the same text twice. Check how alike
  Handshake intros come out and vary them.
- **Video.** A video posted in response is worth 25. XRep can't make videos; a short demo recording
  with a post is the strongest format.

### Listen, then draft (Reddit, X, LinkedIn)
Read what founders are discussing, then turn it into drafts the owner approves in Review & Send.
Mock first, as with every UI change.

- **Reddit (read-only; the owner posts by hand)**
  - Each day, read the hot posts of chosen subreddits (r/SaaS, r/indiehackers, r/SideProject).
    Use Monid's free tools `sft /free/reddit/subreddit-posts` and `sft /free/reddit/comments`.
  - Pick the threads where the owner's experience fits (activation, solo marketing, pricing).
  - Draft one detailed comment per thread into a "Reddit ideas" section of Review & Send, with Copy & Open.
  - Never post automatically: subreddits ban bots, and readers spot them.
- **X:** feed the themes trending on Reddit into the daily drafts as post ideas, backed by the
  owner's real build numbers from the repo scan. Auto-replies could give priority to X posts on the same topics.
- **LinkedIn:** once a week, draft one longer post from the best Reddit thread: the problem,
  what founders said, and what the owner did. Draft only; LinkedIn writes stay off.
- **Limits:** the free tier allows 200 calls a day, shared by the free social tools. One scan
  plus about 5 comment threads uses about 6. Some threads answer "not found"; skip those.

Insight behind it, from r/SaaS on 2026-12-15:
- build-in-public posts with exact numbers get the most engagement;
- detailed advice gets upvoted;
- readers resent bot-written replies.

## To check live
- [ ] Handshake **Run now** with XRep's window covered or minimized (build 12-15 13:52).
- [ ] Daily drafts appear in Review & Send after 08:00.
- [ ] The repo picker on Accounts (Choose…, Rescan now).
- [ ] An approved X draft posts through XRep's background window.
- [ ] Run now on every popup track card.
