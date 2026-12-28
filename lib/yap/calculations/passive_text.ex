defmodule Yap.Calculations.PassiveText do
  @moduledoc """
  Exact text checks for class overrides missing numeric data and for
  optional Ascendancy purchases. Only reviewed lines on the pinned
  identities count. A conditional suffix or a changed amount cannot match.
  """

  @class_bonuses %{
    {"Druid", "druid_class_start1", 53526} => %{attack_damage: 8, spell_damage: 8},
    {"Druid", "druid_class_start2", 50612} => %{attack_damage: 10, spell_damage: 10},
    {"Druid", "druid_class_start3_", 36764} => %{attack_damage: 8, spell_damage: 8},
    {"Druid", "druid_class_start7", 7197} => %{generic_damage: 10},
    {"Druid", "druid_class_start8", 48248} => %{armour_percent: 12, shield_percent: 12},
    {"Druid", "druid_class_start9", 63913} => %{armour_percent: 12, shield_percent: 12},
    {"Druid", "druid_class_start10", 57601} => %{armour_percent: 12, shield_percent: 12},
    {"Druid", "druid_class_start11", 54594} => %{armour_percent: 16, shield_percent: 16, ailment_threshold: 20},
    {"Druid", "druid_class_start16", 14942} => %{generic_damage: 8},
    {"Druid", "druid_class_start17", 36908} => %{generic_damage: 8},
    {"Druid", "druid_class_start18", 25740} => %{generic_damage: 8},
    {"Druid", "druid_class_start19", 56845} => %{generic_damage: 10, area_damage: 10},
    {"Druid", "druid_class_start20", 7130} => %{armour_percent: 15},
    {"Duelist", "duelist_class_start1", 64678} => %{attack_damage: 10},
    {"Duelist", "duelist_class_start2", 59974} => %{attack_damage: 8},
    {"Duelist", "duelist_class_start3", 17021} => %{attack_damage: 8},
    {"Duelist", "duelist_class_start4", 39350} => %{attack_damage: 10},
    {"Duelist", "duelist_class_start5", 63630} => %{attack_damage: 15},
    {"Duelist", "duelist_class_start6", 33232} => %{armour_percent: 15, block_chance: 10},
    {"Duelist", "duelist_class_start7", 52427} => %{stun_threshold: 12},
    {"Duelist", "duelist_class_start8", 64307} => %{stun_threshold: 12},
    {"Duelist", "duelist_class_start9", 49869} => %{stun_threshold: 20},
    {"Duelist", "duelist_class_start10", 38496} => %{block_chance: 3},
    {"Duelist", "duelist_class_start11", 10850} => %{block_chance: 3},
    {"Duelist", "duelist_class_start13", 45174} => %{melee_damage: 10},
    {"Duelist", "duelist_class_start14_", 9} => %{melee_damage: 10},
    {"Duelist", "duelist_class_start15", 404} => %{melee_damage: 10},
    {"Duelist", "duelist_class_start16", 33858} => %{melee_damage: 15},
    {"Duelist", "duelist_class_start17", 59576} => %{attack_speed: 3},
    {"Duelist", "duelist_class_start18", 15734} => %{attack_speed: 3},
    {"Duelist", "duelist_class_start19", 6751} => %{attack_speed: 3},
    {"Duelist", "duelist_class_start20", 19666} => %{armour: 10, evasion: 8},
    {"Duelist", "duelist_class_start21_", 57676} => %{armour: 10, evasion: 8},
    {"Duelist", "duelist_class_start22", 44281} => %{armour_evasion: 12},
    {"Duelist", "duelist_class_start23_", 57470} => %{armour_evasion: 12},
    {"Huntress", "huntress_class_start1", 39263} => %{attack_damage: 10},
    {"Huntress", "huntress_class_start2", 14623} => %{attack_damage: 10},
    {"Huntress", "huntress_class_start3", 22193} => %{attack_damage: 8},
    {"Huntress", "huntress_class_start4", 55896} => %{attack_damage: 8},
    {"Huntress", "huntress_class_start5", 29915} => %{melee_damage: 10, projectile_damage: 10},
    {"Huntress", "huntress_class_start6", 24854} => %{melee_damage: 10, projectile_damage: 10},
    {"Huntress", "huntress_class_start7", 32062} => %{attack_speed: 8, area_of_effect: 6},
    {"Huntress", "huntress_class_start9", 53849} => %{accuracy_percent: 10},
    {"Huntress", "huntress_class_start10", 1247} => %{ailment_threshold: 15},
    {"Huntress", "huntress_class_start11", 18391} => %{ailment_threshold: 15},
    {"Huntress", "huntress_class_start12_", 55535} => %{ailment_threshold: 25},
    {"Huntress", "huntress_class_start13", 28255} => %{melee_damage: 10, projectile_damage: 10},
    {"Huntress", "huntress_class_start17", 53191} => %{accuracy_percent: 8},
    {"Huntress", "huntress_class_start18", 28615} => %{accuracy_percent: 8},
    {"Mercenary", "mercenary_class_start1", 26652} => %{armour: 10, evasion: 8},
    {"Mercenary", "mercenary_class_start2", 36777} => %{armour: 10, evasion: 8},
    {"Mercenary", "mercenary_class_start3", 59960} => %{armour_evasion: 12},
    {"Mercenary", "mercenary_class_start4", 42488} => %{armour_evasion: 12},
    {"Mercenary", "mercenary_class_start5", 29629} => %{armour_evasion: 12},
    {"Mercenary", "mercenary_class_start6_", 57336} => %{armour_evasion: 12},
    {"Mercenary", "mercenary_class_start7", 35307} => %{armour_evasion: 20, stun_threshold: 20},
    {"Mercenary", "mercenary_class_start11_", 28896} => %{attack_speed: 3},
    {"Mercenary", "mercenary_class_start12", 13874} => %{attack_speed: 3},
    {"Mercenary", "mercenary_class_start13", 60883} => %{attack_speed: 3},
    {"Mercenary", "mercenary_class_start14", 37352} => %{projectile_damage: 10},
    {"Mercenary", "mercenary_class_start15", 62665} => %{projectile_damage: 10},
    {"Mercenary", "mercenary_class_start16", 45117} => %{projectile_damage: 10},
    {"Mercenary", "mercenary_class_start17", 53514} => %{projectile_damage: 10},
    {"Mercenary", "mercenary_class_start18", 54456} => %{projectile_damage: 8},
    {"Mercenary", "mercenary_class_start19", 50709} => %{projectile_damage: 8},
    {"Mercenary", "mercenary_class_start20", 17777} => %{projectile_damage: 10},
    {"Mercenary", "mercenary_class_start21", 34802} => %{projectile_damage: 15},
    {"Mercenary", "mercenary_class_start22", 33358} => %{armour_evasion: 20},
    {"Mercenary", "mercenary_class_start23_", 55544} => %{projectile_damage: 15},
    {"Mercenary", "mercenary_class_start24", 39425} => %{cooldown: 5},
    {"Mercenary", "mercenary_class_start25", 18355} => %{cooldown: 5},
    {"Mercenary", "mercenary_class_start26", 36843} => %{area_of_effect: 8, cooldown: 10},
    {"Monk", "monk_class_start1", 29760} => %{evasion: 8, shield: 5},
    {"Monk", "monk_class_start2", 33241} => %{evasion_percent: 12, shield_percent: 12},
    {"Monk", "monk_class_start3", 3549} => %{evasion: 8, shield: 5},
    {"Monk", "monk_class_start4", 2524} => %{evasion_percent: 12, shield_percent: 12},
    {"Monk", "monk_class_start5", 42653} => %{evasion_percent: 12, shield_percent: 12},
    {"Monk", "monk_class_start6_", 25083} => %{evasion_percent: 12, shield_percent: 12},
    {"Monk", "monk_class_start7", 65384} => %{evasion_percent: 24, shield_percent: 24},
    {"Monk", "monk_class_start15", 2416} => %{critical_damage: 15},
    {"Monk", "monk_class_start16", 28840} => %{critical_damage: 15},
    {"Monk", "monk_class_start17", 38879} => %{critical_damage: 15},
    {"Monk", "monk_class_start18", 56040} => %{critical_damage: 15},
    {"Monk", "monk_class_start19", 8656} => %{attack_damage: 10},
    {"Monk", "monk_class_start20", 39694} => %{attack_damage: 10},
    {"Monk", "monk_class_start21_", 39242} => %{skill_speed: 5, mana_regen: 15},
    {"Monk", "monk_class_start22", 49718} => %{skill_speed: 3},
    {"Monk", "monk_class_start23", 19595} => %{skill_speed: 3},
    {"Monk", "monk_class_start26", 6431} => %{extra_cold: 5},
    {"Monk", "monk_class_start27", 53574} => %{extra_lightning: 5},
    {"Monk", "monk_class_start30", 5847} => %{mana_regen: 10},
    {"Monk", "monk_class_start31", 12021} => %{mana_regen: 10},
    {"Monk", "monk_class_start32", 20509} => %{attack_damage: 8},
    {"Monk", "monk_class_start33", 53055} => %{attack_damage: 8},
    {"Monk", "monk_class_start34_", 39650} => %{skill_speed: 8},
    {"Monk", "monk_class_start35", 20125} => %{movement_speed: 4, mana_regen: 15},
    {"Shadow", "shadow_class_start1", 19902} => %{attack_damage: 10},
    {"Shadow", "shadow_class_start2_", 32558} => %{attack_damage: 10},
    {"Shadow", "shadow_class_start3", 35114} => %{attack_damage: 8},
    {"Shadow", "shadow_class_start4", 50624} => %{attack_damage: 8},
    {"Shadow", "shadow_class_start5", 37441} => %{critical_damage: 15},
    {"Shadow", "shadow_class_start6", 40364} => %{critical_damage: 15},
    {"Shadow", "shadow_class_start7", 30276} => %{skill_speed: 8},
    {"Shadow", "shadow_class_start8", 23890} => %{evasion: 8, shield: 5},
    {"Shadow", "shadow_class_start9", 44625} => %{evasion: 8, shield: 5},
    {"Shadow", "shadow_class_start10", 10858} => %{evasion_percent: 12, shield_percent: 12},
    {"Shadow", "shadow_class_start11", 16678} => %{evasion_percent: 12, shield_percent: 12},
    {"Shadow", "shadow_class_start12_", 65297} => %{mana_regen: 10},
    {"Shadow", "shadow_class_start13", 64393} => %{mana_regen: 10},
    {"Shadow", "shadow_class_start14", 3448} => %{movement_speed: 4, mana_regen: 15},
    {"Shadow", "shadow_class_start15__", 39740} => %{attack_damage: 10},
    {"Shadow", "shadow_class_start16", 13829} => %{damaging_duration: 10},
    {"Shadow", "shadow_class_start17", 1907} => %{attack_damage: 10},
    {"Shadow", "shadow_class_start18", 40252} => %{critical_damage: 15},
    {"Shadow", "shadow_class_start19", 44961} => %{critical_damage: 20},
    {"Shadow", "shadow_class_start20", 33738} => %{critical_damage: 15},
    {"Shadow", "shadow_class_start21", 38083} => %{skill_speed: 3},
    {"Shadow", "shadow_class_start22", 53816} => %{skill_speed: 3},
    {"Shadow", "shadow_class_start23", 363} => %{skill_speed: 5, cooldown: 15},
    {"Shadow", "shadow_class_start27", 27741} => %{evasion_percent: 12, shield_percent: 12},
    {"Shadow", "shadow_class_start28", 36513} => %{evasion_percent: 12, shield_percent: 12},
    {"Shadow", "shadow_class_start29", 45285} => %{evasion_percent: 24, shield_percent: 24},
    {"Shadow", "shadow_class_start30", 50744} => %{evasion_percent: 15},
    {"Shadow", "shadow_class_start32_", 2853} => %{evasion_percent: 15},
    {"Warrior", "warrior_class_start1", 62676} => %{armour_percent: 15},
    {"Warrior", "warrior_class_start2", 41377} => %{armour: 20},
    {"Warrior", "warrior_class_start3", 3729} => %{armour: 20},
    {"Warrior", "warrior_class_start4", 39769} => %{armour_percent: 15},
    {"Warrior", "warrior_class_start6", 11560} => %{block_chance: 5},
    {"Warrior", "warrior_class_start7", 49409} => %{block_chance: 5},
    {"Warrior", "warrior_class_start8_", 57198} => %{block_chance: 12},
    {"Warrior", "warrior_class_start9_", 2393} => %{stun_threshold: 12},
    {"Warrior", "warrior_class_start10", 26499} => %{stun_threshold: 25},
    {"Warrior", "warrior_class_start11_", 55798} => %{stun_threshold: 12},
    {"Warrior", "warrior_class_start12", 38144} => %{stun_threshold: 12},
    {"Warrior", "warrior_class_start13", 342} => %{stun_threshold: 12},
    {"Warrior", "warrior_class_start14", 15728} => %{stun_threshold: 12},
    {"Warrior", "warrior_class_start19", 12901} => %{melee_damage: 10},
    {"Warrior", "warrior_class_start20", 58391} => %{melee_damage: 10},
    {"Warrior", "warrior_class_start21_", 31705} => %{melee_damage: 8},
    {"Warrior", "warrior_class_start22", 20811} => %{melee_damage: 8},
    {"Warrior", "warrior_class_start23", 30582} => %{melee_damage: 8},
    {"Warrior", "warrior_class_start24", 44815} => %{melee_damage: 8},
    {"Warrior", "warrior_class_start25", 57116} => %{melee_damage: 10},
    {"Warrior", "warrior_class_start26", 260} => %{melee_damage: 20},
    {"Warrior", "warrior_class_start27", 29747} => %{melee_damage: 10},
    {"Warrior", "warrior_class_start28", 61342} => %{attack_area_damage: 10},
    {"Warrior", "warrior_class_start29", 27288} => %{attack_area_damage: 10},
    {"Warrior", "warrior_class_start31", 2327} => %{melee_damage: 16},
    {"Warrior", "warrior_class_start32", 38272} => %{armour_percent: 15},
    {"Witch", "chaos_witch1", 40885} => %{chaos_damage: 10},
    {"Witch", "chaos_witch4", 10941} => %{chaos_damage: 20, skill_duration: 18},
    {"Witch", "mana_witch1", 38659} => %{mana_regen: 10},
    {"Witch", "mana_witch2_", 31204} => %{mana_regen: 10},
    {"Witch", "minion_defence_witch1", 21429} => %{minion_life: 10},
    {"Witch", "minion_defence_witch2__", 29472} => %{minion_life: 10},
    {"Witch", "minion_defence_witch4", 48235} => %{minion_life: 10},
    {"Witch", "minion_defence_witch5", 19990} => %{minion_life: 10},
    {"Witch", "minion_defence_witch8", 48926} => %{minion_life: 15},
    {"Witch", "minion_offence_witch1", 183} => %{minion_damage: 10},
    {"Witch", "minion_offence_witch4", 17324} => %{minion_damage: 20},
    {"Witch", "physical_witch1", 18040} => %{physical_damage: 12},
    {"Witch", "physical_witch4_", 64801} => %{extra_physical: 5, physical_damage: 20},
    {"Witch", "spell_and_minion_damage1", 17306} => %{spell_damage: 10, minion_damage: 10},
    {"Witch", "spell_and_minion_damage2", 27384} => %{spell_damage: 10, minion_damage: 10},
    {"Witch", "spell_and_minion_damage3", 31707} => %{spell_damage: 8, minion_damage: 8},
    {"Witch", "spell_and_minion_damage4", 37463} => %{spell_damage: 8, minion_damage: 8},
    {"Witch", "spell_and_minion_damage5", 53140} => %{spell_damage: 8, minion_damage: 8},
    {"Witch", "spell_and_minion_damage6", 19602} => %{spell_damage: 8, minion_damage: 8},
    {"Witch", "witch_notable1", 5788} => %{spell_damage: 16, minion_damage: 16},
    {"Witch", "witch_start1", 15545} => %{physical_damage: 10},
    {"Witch", "witch_start2", 61436} => %{minion_damage: 10},
    {"Witch", "witch_start3", 10903} => %{chaos_damage: 10}
  }

  def class_bonuses(class, %{id: id, hash: hash, text: text}) do
    @class_bonuses
    |> Map.get({class, id, hash}, %{})
    |> Map.filter(fn {stat, n} -> line(stat, n) in text end)
  end

  # Cower Before the First Ones has five damage lines. Both pinned
  # numeric exports omit Chaos. A later numeric value takes precedence.
  def supplement(%{id: "oracle_hierarchy7", hash: 12940, text: text}, values) do
    if line(:chaos_damage, 30) in text do
      Map.put_new(values, :chaos_damage, 30)
    else
      values
    end
  end

  def supplement(_, values), do: values

  # Fail closed on extra grants, buffs or a mismatch with the tree text.
  def ascendancy?(%{source: source, text: text}, stats) do
    metadata = Map.drop(source, ~w(id stats from_hash))
    lines = Enum.map(source["stats"], fn {id, n} -> ascendancy_line(stats[id], n) end)

    metadata === %{"skill_points" => 0, "weapon_set_points" => 0} and
      nil not in lines and Enum.sort(lines) == Enum.sort(text)
  end

  defp ascendancy_line([:armour_percent, :evasion_percent], n), do: line(:armour_evasion, n)

  defp ascendancy_line([:armour_percent, :evasion_percent, :shield_percent], n),
    do: "#{n}% increased [Armour], [Evasion] and [EnergyShield|Energy Shield]"

  defp ascendancy_line([:fire, :cold, :lightning], n),
    do: "+#{n}% to all [ElementalDamage|Elemental] [Resistances]"

  defp ascendancy_line([:str, :dex, :int], n), do: "+#{n} to all [Attributes]"
  defp ascendancy_line([:str_percent, :dex_percent, :int_percent], n), do: "#{n}% increased [Attributes]"
  defp ascendancy_line([key], n), do: line(key, n)
  defp ascendancy_line(_, _), do: nil

  defp line(:poison, n), do: "#{n}% increased [BuffMagnitude|Magnitude] of [Poison] you inflict"
  defp line(:decay, n), do: "#{n}% increased [Decay] inflicted"
  defp line(:damaging_duration, n), do: "#{n}% increased Duration of [DamagingAilments|Damaging Ailments] on Enemies"
  defp line(:life_percent, n), do: "#{n}% increased maximum Life"

  defp line(:hit_unique, n),
    do: "#{n}% increased damage with [Hit|Hits] against [Rarity|Unique] enemies"

  defp line(:critical_unique, n),
    do: "#{n}% increased [CriticalDamageBonus|Critical Damage Bonus] against [MonsterRarity|Unique] Enemies"

  defp line(:str_percent, n), do: "#{n}% increased [Strength]"
  defp line(:armour, n), do: "+#{n} to [Armour]"
  defp line(:armour_percent, n), do: "#{n}% increased [Armour]"
  defp line(:armour_evasion, n), do: "#{n}% increased [Armour] and [Evasion] Rating"

  defp line(:generic_damage, n), do: "#{n}% increased Damage"
  defp line(:area_damage, n), do: "#{n}% increased Area Damage"
  defp line(:attack_area_damage, n), do: "#{n}% increased [Attack] Area Damage"
  defp line(:extra_physical, n), do: "[Gain] #{n}% of Damage as Extra [Physical] Damage"
  defp line(:extra_cold, n), do: "[Gain] #{n}% of Damage as Extra [Cold] Damage"
  defp line(:extra_lightning, n), do: "[Gain] #{n}% of Damage as Extra [Lightning] Damage"
  defp line(:extra_chaos, n), do: "[Gain] #{n}% of Damage as Extra [Chaos] Damage"
  defp line(:attack_damage, n), do: "#{n}% increased [Attack] Damage"
  defp line(:attack_speed, n), do: "#{n}% increased [Attack] Speed"
  defp line(:physical_damage, n), do: "#{n}% increased [Physical] Damage"
  defp line(:skill_speed, n), do: "#{n}% increased [SkillSpeed|Skill Speed]"
  defp line(:evasion, n), do: "+#{n} to [Evasion] Rating"
  defp line(:shield, n), do: "+#{n} to maximum [EnergyShield|Energy Shield]"
  defp line(:evasion_percent, n), do: "#{n}% increased [Evasion|Evasion Rating]"
  defp line(:shield_percent, n), do: "#{n}% increased maximum [EnergyShield|Energy Shield]"
  defp line(:elemental_damage, n), do: "#{n}% increased [ElementalDamage|Elemental Damage]"
  defp line(:fire_damage, n), do: "#{n}% increased [Fire] Damage"
  defp line(:chaos_damage, n), do: "#{n}% increased [Chaos] Damage"
  defp line(:spell_damage, n), do: "#{n}% increased [Spell] Damage"
  defp line(:projectile_damage, n), do: "#{n}% increased [Projectile] Damage"
  defp line(:melee_damage, n), do: "#{n}% increased [Melee] Damage"
  defp line(:minion_damage, n), do: "[Minion|Minions] deal #{n}% increased Damage"
  defp line(:minion_life, n), do: "[Minion|Minions] have #{n}% increased maximum Life"
  defp line(:companion_damage, n), do: "[Companion|Companions] deal #{n}% increased Damage"
  defp line(:companion_life, n), do: "[Companion|Companions] have #{n}% increased maximum Life"
  defp line(:totem_damage, n), do: "#{n}% increased [Totem|Totem] Damage"
  defp line(:cast_speed, n), do: "#{n}% increased Cast Speed"
  defp line(:movement_speed, n), do: "#{n}% increased Movement Speed"
  defp line(:critical_damage, n), do: "#{n}% increased [CriticalDamageBonus|Critical Damage Bonus]"
  defp line(:accuracy_percent, n), do: "#{n}% increased [Accuracy] Rating"
  defp line(:projectile_speed, n), do: "#{n}% increased [Projectile] Speed"
  defp line(:cooldown, n), do: "#{n}% increased [CooldownRecovery|Cooldown Recovery Rate]"
  defp line(:area_of_effect, n), do: "#{n}% increased Area of Effect"
  defp line(:mana_regen, n), do: "#{n}% increased Mana Regeneration Rate"
  defp line(:life_regen, n), do: "#{n}% increased Life Regeneration rate"
  defp line(:mana_percent, n), do: "#{n}% increased maximum Mana"
  defp line(:block_chance, n), do: "#{n}% increased [Block] chance"
  defp line(:fire, n), do: "+#{n}% to [Resistances|Fire Resistance]"
  defp line(:chaos, n), do: "+#{n}% to [Resistances|Chaos Resistance]"
  defp line(:shock, n), do: "#{n}% increased [BuffMagnitude|Magnitude] of [Shock|Shock] you inflict"
  defp line(:chill, n), do: "#{n}% increased [BuffMagnitude|Magnitude] of [Chill] you inflict"
  defp line(:skill_duration, n), do: "#{n}% increased Skill Effect Duration"
  defp line(:ailment_threshold, n), do: "#{n}% increased [AilmentThreshold|Elemental Ailment Threshold]"
  defp line(:stun_threshold, n), do: "#{n}% increased [StunThreshold|Stun Threshold]"
  defp line(_, _), do: nil
end
