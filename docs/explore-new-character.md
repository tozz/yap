# Explore proposal for a new character

The player knows their class and may already have an Ascendancy in mind. The question is “What can I play from the start, and what should I aim for next?” This is a follow-up to Improve. The controls and generation described here are proposed.

## What the player gets

Start with a class, an optional Ascendancy and any must-have skills, mechanics or passives. Offer a small choice of play styles if the player only knows the class. Show what each one needs to work, which assumptions are still unverified and what changes when the key item drops.

For the chosen direction, propose an editable guide with the following milestones.

1. **Getting started** gives a playable skill setup, a connected tree and ordinary Gear targets that work without a specific unique.
2. **Ready to switch** names the actual trigger for a change, such as a weapon, a support, a Spirit threshold or an Ascendancy purchase. Include a way to keep progressing if the trigger never arrives.
3. **Target setup** combines the completed tree, skill links, weapon sets and slot priorities. Show the cost of switching from the previous milestone and which pieces can be replaced.

If an essential mechanic needs a specific unique, explain when the build can first use it. If no allowed setup can satisfy a required mechanic, say which requirement stops the plan and offer a choice of changes.

## Unavailable items

Keep exclusions private to the plan. Let the player exclude an item directly from a suggestion and regenerate the affected stages. Apply the exclusion before searching for single items, pairs, mechanic sources, alternative trees and interim Gear targets. Validate it again on the final guide. An excluded item stays excluded even if the collection contains a copy. Existing equipment and saved guides remain untouched.

For solo self-found play, avoid assuming access to trade. An unowned drop can be an optional future branch with a fallback. Let the player exclude individual expensive or inaccessible items regardless of play mode. Avoid inferring price or availability from the item catalogue. Match exclusions to reviewed item identities across patches and flag any ambiguous match before generating again.

## What to reuse

- Start with the pinned game data and [Routes](../lib/yap/explore/routing.ex) for connected trees at each allowance. Compare only compatible Ascendancies when one was left open.
- Use [Discover](../lib/yap/explore/discovery.ex) to identify verified sources. Check [weapon and skill dependencies](explore-weapon-sets.md) on every set before presenting a working setup.
- Reuse [Improve](../lib/yap/explore/improvement.ex) to price nearby changes when a player enters real items. Keep hypothetical gear in guide targets. Without weapon ranges or required rolls, explain which stats matter and withhold the numerical gain.
- Validate the whole proposed guide on the server. Preview changes and save a new private build on acceptance. Never write hypothetical items into the collection.

## Reference checks

| Starting point | Expected result |
| --- | --- |
| Poison Assassin without Plaguefinger | Offer a physical or chaos route. Explain where elemental damage would begin contributing to poison if the gloves became available. |
| Poison Assassin excluding Plaguefinger | Recalculate the route without the gloves, including interim items and pair suggestions. Explain any unmet all-hit requirement. |
| Spirit Walker excluding Sylvan’s Effigy | Check a two-type setup with Trusted Kinship. Keep a request for three types unresolved unless another allowed source proves it. Flag unknown Spirit costs on each set. |
| Class only, no owned items | Offer playable directions with their required inputs and fallback paths. Leave damage comparisons unranked until their inputs support a measured comparison. |
