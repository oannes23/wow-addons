# Changelog

## 0.4.0
- **Cost per skill point comes first.** Each step now leads with what a skill point costs (gold; green with a `+` when the step earns money), and the header shows the route's average.
- **Options for every step.** A third line under each step names the next-cheapest recipes for the same skill range with their cost per point. Recipes you don't have yet are marked `(learn)` (trainer) or `(recipe)` (a recipe item). The route itself still only plans recipes you know or can learn at a trainer.
- **What a step's product sells for.** For steps that make an item, the third line says where the plan sells it (for example `Horde 6 × 1s 2c, vendor 13 × 20c`). Click **?** on a step for the details: every way out (each auction house's price after the cut and how many it can take, disenchant, vendor), which one the plan counts on, the three options, and how to get any recipe you're missing.
- **Switch exits off.** `/athanor exit ah off` (or `de`, `vendor`), or the Orrery menu: Athanor then never counts on auctioning, disenchanting or vendoring what you craft. Routes, the Profit view and cooldown values all change to match, and the header shows which exits are on. Buying from the auction house is not affected.
- **Missing recipes.** The details show how to learn each missing recipe: the trainer (with the skill and cost once you've visited one), or the recipe item with its current auction price at each house, the vendor price if you've seen a vendor sell it, and where the game says it comes from.
- **Polestar (optional).** With the Polestar addon installed, the details also say where Polestar finds the recipe (vendor, drop, quest), and **Guide me** opens Polestar's guide to it with the arrow. The new **Polestar** button (or `/athanor polestar`) opens your route as a Polestar guide that follows your skill and updates as you buy. Without Polestar, nothing changes.
- Needs the new ladder data (recipe items with their auction prices); with older data the missing-recipe line shows the recipe's name only.

## 0.3.0
- Settings in the Orrery minimap menu when Orrery is installed (SPEC D-013); the slash command works as before.

## 0.2.0
- **Three views.** The panel now has Route, Profit and Cooldowns buttons (also `/athanor view route|profit|cooldowns`). It remembers the last one you picked.
- **Profit** lists the recipes you know whose product sells for more than its materials, best first by expected profit per day. Each line shows the profit per craft, the profit per day with how many crafts that takes, every place it sells (auction houses first, then vendor or disenchant), and where each material is cheapest. **Open** selects the recipe. Athanor picks the number of crafts a day that earns the most: it counts only your share of what each auction house buys in a day, what the materials listed right now can cover, and the recipe's cooldown, and stops at 100 a day ("100+ crafts"). Enchants aren't listed (they make no item). Items that bind when picked up can't be sold on the auction house; they're valued at the vendor or disenchant price instead.
- **Auction house values are more cautious.** A product's auction value is now what you keep after the cut and after the deposits you lose on listings that expire, and Athanor assumes you sell only a share of the market's sales. Levelling routes and profits use the same values.
- **Cooldowns** shows the cooldowns your characters have (transmutes count as one, since they share it; Mooncloth), when each is ready, and the best value of a craft today. Open each character's profession window once so Athanor can read their cooldowns; a craft updates them right away. `/athanor cd` prints the whole list in chat, with the profession window closed too; `/athanor cd forget NAME` removes a character.
- **Shopping list for Wuwei.** Athanor saves what the route's visible steps still need you to buy (beyond what's in your bags and bank), where, and for which character, so Wuwei can show it at the auction house. It keeps updating as you buy, after the profession window is closed.
- Looking at someone else's profession (a link, a guild list or an NPC's crafting) no longer changes your cooldowns, shopping list or craft log.

## 0.1.0
- **First release.** A panel beside the profession window shows the cheapest expected route from your skill to your cap (or `/athanor target N`), for every crafting profession plus Cooking and First Aid.
- **Each step** shows its colour, the skill range, the recipe and how many crafts it should take, and the expected cost per point. **Open** selects the recipe in Blizzard's window. The line under it lists what to buy beyond what's in your bags and where: vendor, Horde AH, Blackwater AH, or a cheap item to disenchant.
- **Prices** come from the exported auction snapshots of both houses, bought cheapest-first across listings. Vendor-sold reagents are always priced at the vendor. Outputs are valued at what the AH can really absorb (about three days of sales); the rest counts at its disenchant or vendor value. Enchanting wands can't be disenchanted and aren't counted as if they could.
- **Visit your trainer once per tier** so the route uses the trainer's real learn levels. Until then they are estimated and marked `~level`. A reagent vendor visit records what that vendor really sells.
- Each craft is logged (skill before and after) so the real yellow/green skill-up rate can be fitted later.
