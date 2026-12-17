# Nezzur's Mail

## 1.2.1

- **Items now land on the right category button.** Forever files many items the way the original game did (potions, food and bandages as plain "Consumable"; cloth, leather, ore and enchanting materials as plain "Trade Goods"), so buttons like Herbs, Cloth or Potions could stay empty. Items are now also recognized by name, by their Food/Drink effect, and herbs by item ID. Checked against all 24,144 Forever items.
- Metal & Stone no longer takes sharpening or grinding stones; Cooking also takes wings, ribs, livers, snouts, flesh, spider legs and spices; ales, rum and fish no longer count as potions.
- Recipes are never treated as profession tools or crates (so "Plans: ... Hammer" can be sent again), keys are never crates, and quivers and ammo pouches count as bags.
- `/nezzmail item` also shows an item's use effect.

## 1.2.0

- **A button for every item category.** The strip above the panel now has a button for each category you tick under Options (BoE gear, mage scrolls, writs, recipes, gems, bags, crates, food, potions, consumables, class reagents, ammo, everything else, plus the trade goods buttons). Only categories you have are shown (or tick "Always show ALL category filter buttons"). "Everything unbound" is always the first button, rows fill from the bottom left, and the strip is only as big as its buttons.
- **Take a category back out of a letter.** Categories that are in the letter light up in gold with a count; click a lit button to put just those items back in your bags.
- **Bank and guild bank buttons.** While the bank or guild bank is open, the category buttons sit on top of your bags (including Bagnon's bag window) and deposit a category in one click. At the bank, a second strip on the bank window withdraws a category. They follow the windows as you move them and stop at once if the bank closes. Guild bank withdrawals aren't included (daily limits and permissions).
- **Failed auctions on item tooltips.** Expired auctions are counted when you collect them, with the price you listed at; a small box under the item's tooltip shows how many times it failed and the lowest price that didn't sell. Option under General.
- **Quest items, junk and profession tools are never attached** (they're gone from the category list).
- A small settings button at the end of every button strip; right-clicking a category button opens the same page. The Options page "Attaching" is now "Item Categories".

## 1.1.3

- **The command is now `/nezzmail`** (or `/nezzurmail`), e.g. `/nezzmail options`. The old `/nmail` still works.
- **Mage scrolls:** Forever's undeciphered "Scroll: …" drops are now attached by the "unbound items" button. They have their own category, on by default (Options → Attaching).
- **Writs:** Craftsman's Writs and Sealed Writs are now attached by the "unbound items" button. They have their own category, on by default.
- **New command `/nezzmail item [item]`:** shift-click an item into it to see which attach button takes it, how many you have, and whether any are soulbound. Handy when something doesn't show up.

## 1.1.2

- **Fixed:** the To field could fill in the name of the character you're playing. This happened when that character had been saved to Favorites (for example from another alt before it was ever logged in). Now, when such a character logs in, it moves from Favorites to Alts, keeps its default-recipient setting, and a short note appears in chat.

## 1.1.1

- **New Options window**, laid out like the game's own Options: a category list on the left (Chat, Summary detail, Attaching, General), page titles, a column of tick boxes, arrow selectors for the summary detail, and a Defaults button on every page. Much shorter than before.
- **Reagent bag:** the attach buttons now look in your reagent bag too. Turn it off under Options → Attaching.
- **More choices for the "unbound items" button:** class reagents and poisons (ankhs, powders, candles, runes, soul shards, rogue poisons) and arrows and bullets. Both are left out by default.
- New option: show or hide the alt panel beside Send Mail (Options → General).

## 1.1.0

- **Attach all in one click.** A row of buttons above the panel attaches every stack of one kind from your bags: Cloth, Leather, Metal & Stone, Herbs, Enchanting, Cooking, other trade goods, and everything unbound. Each button shows how many stacks you have and is grayed out when you have none. A letter holds 12 items; if you have more, send it and click again. Soulbound items are skipped.
- **Choose what "everything unbound" includes** in Options (or right-click the button): BoE gear, trade goods, recipes, gems, bags, crates and lockboxes, food and drink, potions and flasks, other consumables, profession tools, quest items, junk, and everything else. Food, potions, consumables, tools, quest items and junk are left out by default.
- **Auction sales in chat as you collect them**: each sale is shown the moment you take the money, with a clickable item link, the price (and price each for stacks), what you got after the auction house cut, and the buyer when the game provides it. `/nmail sales [N]` lists your recent sales with a total.
- **Gold in chat uses coin icons** (gold, silver and copper) everywhere.
- The panel now reminds you to log in once on each alt to add it to the list.
- The Favorites star beside the To field is smaller and sits tighter to the box, so a large postage cost no longer runs under it.

## 1.0.0

First public release, for World of Warcraft: Forever.

- **Alt list beside the Send Mail tab.** Your characters on tiles with class icon, full name and level. Click one to put it in the To field. Pin characters to the top and drag them into any order.
- **Favorites.** Click the star beside the To field to save anyone who isn't your alt (a guild banker, a friend). Their class and level fill in once you've seen them.
- **Banking alts and a default recipient.** Mark banking alts, and pick one character (alt or favorite) to fill the To field automatically. It's never filled with the character you're playing.
- **Automatic subject.** The gold you're sending ("12g 50s"), or the first item attached ("Linen Cloth (20)"), with ", COD 5g" added for cash on delivery. Your own typed subject is never overwritten.
- **Mailbox summary in chat** when you close the mailbox: gold and items in and out, including auction sales, won and expired auctions, outbid refunds, postage and COD. Names colored by class.
- **Auction house summary**: gold spent and refunded while the auction house was open.
- **Options** (gear button on the panel, or `/nmail options`): summaries on or off; gold by source, totals only, or hidden; items by name, grouped by type ("4x Uncommon Weapons, 55x Metal & Stone"), as a count, or hidden.
- The panel can be hidden with its arrow button, and brought back with the small tab beside the mailbox.
