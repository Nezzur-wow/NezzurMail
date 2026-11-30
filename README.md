# Nezzur's Mail

Send mail to your alts in one click, get sensible subjects filled in for you, and see what came and went every time you close the mailbox. Made for **World of Warcraft: Forever**.

## Features

### Your alts beside the mailbox
When you open the **Send Mail** tab, a panel appears to the right of the mailbox listing your other characters. Each one is a tile showing its class icon, full name and level, in its class color.

- **Click** a tile to put that character in the To field.
- **Right-click** for options: pin to the top, mark as a banking alt, make it the default recipient, or hide it.
- **Drag** pinned characters into whatever order you like. Everyone else is listed alphabetically.
- A character joins the list the first time you log in on it with Nezzur's Mail enabled.

### Favorites
Mail someone often who isn't your alt? Type their name in the To field and click the **star** beside it. They're saved under **Favorites**, and their class and level fill in once you've targeted or moused over them.

### Attach all in one click
A row of buttons above the panel attaches every stack of one kind from your bags: **Cloth, Leather, Metal & Stone, Herbs, Enchanting, Cooking**, **other trade goods**, and **everything unbound** (anything that isn't soulbound). Choose what the unbound button includes in Options (or right-click it): BoE gear, trade goods, mage scrolls (Forever's undeciphered "Scroll: …" drops), writs (Craftsman's Writs and Sealed Writs), recipes, gems, bags, crates and lockboxes, food and drink, potions and flasks, other consumables, profession tools, class reagents and poisons (ankhs, powders, candles, runes, soul shards, rogue poisons), arrows and bullets, quest items, junk, and everything else. Food, potions, consumables, tools, class reagents, ammo, quest items and junk are left out by default. Each button shows how many stacks you have; it's grayed out when you have none. A letter holds 12 items, so if you have more, send the letter and click again. Soulbound items are skipped. Your reagent bag is included too (you can turn that off in Options).

### Default recipient
Pick one character, alt or favorite, to fill the To field automatically whenever you open Send Mail and after each letter you send. It's never filled in with the character you're playing.

### Automatic subjects
The subject is filled in for you:
- the gold you're sending, like **12g 50s 3c**
- otherwise the first item attached, like **Linen Cloth (20)**
- for cash on delivery, the charge is added: **Linen Cloth (20), COD 5g**

Anything you type yourself is never overwritten.

### A summary when you close the mailbox
A short report in chat of everything that came in and went out:
- gold from auction sales, outbid refunds, COD payments and other players
- items from players, auctions won, and expired or canceled auctions
- gold and items you sent, postage and COD paid
- a net total

Player names are shown in their class color (gray if the class isn't known yet). Closing the auction house gives its own summary of gold spent and refunded.

### Options
Open with the **gear** button on the panel or `/nezzmail options`:
- turn the mailbox and auction house summaries on or off
- gold: by source and recipient, totals only, or hidden
- items: every item by name, grouped by type (**4x Uncommon Weapons, 55x Metal & Stone**), just a count, or hidden
- **Show last summary** redraws your last mailbox visit with the current settings

The panel can be tucked away with its arrow button and brought back with the small tab beside the mailbox.

## Commands
- `/nezzmail options` — open the options window
- `/nezzmail last` — show the last mailbox and auction house summaries
- `/nezzmail sales [N]` — show your last N auction sales (20 by default)
- `/nezzmail summary` — turn the mailbox summary on or off
- `/nezzmail panel` — hide or show the alt panel
- `/nezzmail unhide` — bring back characters you hid from the list
- `/nezzmail forget Name` — remove a deleted character
- `/nezzmail item [item]` — shift-click an item into the command to see which attach button takes it
- `/nezzmail debug` — show mail actions and gold changes in chat (for bug reports)

## Notes
- English client only for now.
- Settings are saved account-wide.
- Found a bug? Turn on `/nezzmail debug`, repeat what went wrong, and include the chat lines in your report.

## License
MIT. See LICENSE.
