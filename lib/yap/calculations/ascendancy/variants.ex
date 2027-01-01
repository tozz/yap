defmodule Yap.Calculations.Ascendancy.Variants do
  @moduledoc """
  Propose a reviewed variant when planning a complete tree. A proposal
  lives on the preview tree. It never becomes a required choice.
  """

  alias Yap.Calculations.Passives
  alias Yap.Calculations.Mechanics.Release

  @variants %{
    "30726" => {"Duelist", "Duelist1", ~w(19496 49529 52303)},
    "34566" => {"Duelist", "Duelist1", ~w(49874)},
    "57008" => {"Duelist", "Duelist1", ~w(25284)},
    "52121" => {"Duelist", "Duelist2", ~w(996 48839)},
    "42416" => {"Ranger", "Ranger1", ~w(41875 59542)},
    "52395" => {"Monk", "Monk3", ~w(664 56331 26283)}
  }

  # A selectable grant has no independent passive row. Check the same
  # choice against its original class and parent during a release scan.
  def select(tree, gear, key, value) when is_map_key(@variants, key) do
    {class, branch, options} = @variants[key]

    with true <- value in options,
         %{} = character <- tree.classes[class],
         %{"ascendancyId" => ^branch} <- tree.nodes[key],
         true <- Enum.any?(character["ascendancies"] || [], &(&1["id"] == branch)),
         true <- Release.allocation?(gear, %{"allocated" => %{key => value}}) do
      {entries, _} = Passives.resolve(tree, gear, character, branch, %{key => value})
      entries[key]
    else
      _ -> nil
    end
  end

  # The variant text and, where present, its separate child passive
  # must still resolve on this exact socket when checking a new export.
  def reviewed(tree, gear, key) when is_map_key(@variants, key) do
    {_, _, options} = @variants[key]
    socket = tree.nodes[key]

    valid =
      socket["isNotable"] == true and
        Enum.all?(options, fn value ->
          entry = select(tree, gear, key, value)
          entry != nil and is_binary(reason(key, entry))
        end)

    if valid, do: options, else: :drift
  end

  def reviewed(_, _, _), do: nil

  # Only options backed by their own passive have a separate release
  # decision. A change to an unrelated sibling cannot invalidate this one.
  def children("34566"), do: ["49874"]
  def children(_), do: []

  def child?(%{
        hash: 49874,
        source: %{"skill_points" => 0, "weapon_set_points" => 0, "stats" => stats} = source,
        text: [
          "+200 to maximum Life",
          "[Attack|Attacks] gain added [Physical] damage equal to 15% of their Life Cost",
          "Using a Mana [Flask] grants [Guard] equal to 100% of Flask's recovery amount for 4 seconds"
        ]
      }) do
    Map.drop(source, ~w(id stats from_hash skill_points weapon_set_points)) == %{} and
      stats == %{
        "attack_added_physical_damage_%_of_life_cost" => 15,
        "base_maximum_life" => 200,
        "using_mana_flask_grants_%_recovery_amount_as_guard_for_4s" => 100
      }
  end

  def child?(_), do: false

  def propose(tree, request, gear, use, existing) do
    branch = request.goal.ascendancy

    selected =
      for {key, value} <- options(branch, use),
          key in request.asc_choices,
          not is_map_key(request.required, key),
          Release.allocation?(gear, %{"allocated" => %{key => value}}),
          into: %{},
          do: {key, value}

    {entries, _} = Passives.resolve(tree, gear, tree.classes[request.class], branch, selected)

    known = Map.filter(existing, fn {_, entry} -> not is_nil(entry.choice) end)

    for {key, entry} <- Map.merge(known, entries),
        reason = guidance(key, entry, use),
        into: %{} do
      rank = if active?(key, entry, use), do: priority(key), else: 0
      value = request.required[key] || request.state["allocated"][key] || selected[key]
      {key, %{key: key, rank: rank, name: entry.name, reason: reason, value: value}}
    end
  end

  defp options("Duelist1", use) do
    youth =
      cond do
        use[:sandblast] && use.heavy_stun && use.immobilise -> "52303"
        use.slam -> "19496"
        use.physical_hit and use.life -> "49529"
        true -> "52303"
      end

    [{"30726", youth}, {"57008", "25284"}, {"34566", "49874"}]
  end

  defp options("Duelist2", use) do
    [{"52121", if(use.boss, do: "48839", else: "996")}]
  end

  defp options("Monk3", use) when use.active do
    cond do
      use.hit and use.non_fire -> [{"52395", "664"}]
      use.life -> [{"52395", "56331"}]
      use.mana -> [{"52395", "26283"}]
      true -> []
    end
  end

  # A skill can scale with projectile count without dealing a projectile
  # hit. Proximity is then a connector only, never a damage bonus.
  defp options("Ranger1", use) when use.projectile_hit or use.additional_projectile do
    [{"42416", if(use.close_projectile, do: "41875", else: "59542")}]
  end

  defp options(_, _), do: []

  defp priority("42416"), do: 16
  defp priority("52121"), do: 15
  defp priority("34566"), do: 30
  defp priority("52395"), do: 30
  defp priority(_), do: 20

  # Opening a branch can still be worthwhile when an optional skill
  # has no trigger. Explain its condition but don't claim it is active.
  def active?("30726", %{choice: %{id: "19496"}}, use), do: use.slam
  def active?("30726", %{choice: %{id: "49529"}}, use), do: use.physical_hit and use.life
  def active?("30726", %{choice: %{id: "52303"}}, use), do: use.heavy_stun and use.immobilise
  def active?("42416", _, use), do: use.projectile_hit
  def active?("34566", _, use), do: use.life
  def active?("52395", %{choice: %{id: "664"}}, use), do: use.hit and use.non_fire
  def active?("52395", %{choice: %{id: "56331"}}, use), do: use.active and use.life
  def active?("52395", %{choice: %{id: "26283"}}, use), do: use.active and use.mana
  def active?(_, _, use), do: use.active

  def guidance(key, entry, use) do
    case reason(key, entry) do
      nil ->
        nil

      _ when key == "34566" and not use.life ->
        "Your maximum Life stays at one. Using a Mana Flask can still grant Guard for four seconds."

      _ when key == "30726" and entry.choice.id == "52303" and not use.immobilise ->
        "Sand of the Dunes needs a Heavy Stun. This setup cannot immobilise enemies."

      _ when key == "42416" and not use.projectile_hit ->
        "Opens the projectile branch. The distance bonus requires projectile hits."

      _ when key == "52395" ->
        if active?(key, entry, use) do
          reason(key, entry)
        else
          "Remnants are easier to collect. Check whether the selected Flame can help this character."
        end

      text ->
        text
    end
  end

  defp reason(key, %{source: %{"skill_points" => 0, "weapon_set_points" => 0} = source} = entry) do
    if Map.drop(source, ~w(id stats from_hash skill_points weapon_set_points)) == %{} do
      describe(key, entry)
    end
  end

  defp reason(_, _), do: nil

  defp describe("52395", %{
         source: %{
           "id" => "AscendancyMonk3Notable6_Choice",
           "stats" => %{"remnant_effect_+%" => 50, "remnant_pickup_range_+%" => 50} = stats
         },
         choice: %{source: nil, grants: nil} = option
       })
       when map_size(stats) == 2 do
    case option do
      %{
        id: "664",
        text: ["All [FlamesOfChayula|Flames of Chayula] that you manifest are [PurpleFlamesOfChayula|Purple]"]
      } ->
        "Collect Purple Flames from Into the Breach for extra Chaos damage. The bonus depends on pickups."

      %{id: "56331", text: ["All [FlamesOfChayula|Flames of Chayula] that you manifest are [RedFlamesOfChayula|Red]"]} ->
        "Collect Red Flames from Into the Breach to leech Life."

      %{id: "26283", text: ["All [FlamesOfChayula|Flames of Chayula] that you manifest are [BlueFlamesOfChayula|Blue]"]} ->
        "Collect Blue Flames from Into the Breach to leech Mana."

      _ ->
        nil
    end
  end

  defp describe("30726", %{source: %{"stats" => %{"dummy_display_weaponmaster_youth" => 1} = stats}, choice: choice})
       when map_size(stats) == 1 do
    case choice do
      %{
        id: "19496",
        grants: %{"Blades of the Blackguard" => %{"description" => description}},
        text: ["Grants Skill: <underline>{Blades of the Blackguard}"]
      }
      when is_binary(description) ->
        if String.contains?(description, "[Slam|Slams] [Trigger] Blades of the Blackguard") do
          "Grants Blades of the Blackguard. Use a slam to trigger the blades."
        end

      %{
        id: "49529",
        grants: %{"Blood of the Arena" => %{"description" => description}},
        text: ["Grants Skill: <underline>{Blood of the Arena}"]
      }
      when is_binary(description) ->
        if String.contains?(
             description,
             "[Physical] [Hit|Hits] cause [BloodLoss|Blood Loss], and [LifeLeech|Leech] Life"
           ) do
          "Grants Blood of the Arena. While active, physical hits cause Blood Loss and leech Life."
        end

      %{
        id: "52303",
        grants: %{"Sand of the Dunes" => %{"description" => description}},
        text: ["Grants Skill: <underline>{Sand of the Dunes}"]
      }
      when is_binary(description) ->
        if String.contains?(description, "[Trigger] a Sand Disk when you [HeavyStun|Heavy Stun]") do
          "Grants Sand of the Dunes. A Heavy Stun can trigger a Sand Disk."
        end

      _ ->
        nil
    end
  end

  defp describe("34566", %{
         source: %{"stats" => %{"dummy_display_weaponmaster_culture" => 1} = parent},
         choice: option
       }) do
    if map_size(parent) == 1 and child?(option) do
      "#{option.name} grants 200 maximum Life. Using a Mana Flask grants Guard for four seconds."
    end
  end

  defp describe("57008", %{
         source: %{"stats" => stats},
         choice: %{
           id: "25284",
           text: [
             "[Deflect] [Hit|Hits] you take if you haven't [Deflect|Deflected] [Recently]",
             "[Deflect|Deflecting] grants a Frenzy [Charges|Charge] if you haven't [Deflect|Deflected] [Recently]"
           ]
         }
       }) do
    if stats == %{}, do: "Deflect a hit and gain a Frenzy Charge if you have not deflected recently."
  end

  defp describe("52121", %{source: %{"stats" => %{"skill_glory_gain_per_2_seconds" => 3} = stats}, choice: choice})
       when map_size(stats) == 1 do
    case choice do
      %{
        id: "48839",
        text: [
          "15% more Damage while a single Rare or Unique enemy is in your [Presence]",
          "15% less Damage taken while [Surrounded]"
        ]
      } ->
        "Gain Glory over time. Deal more damage near a single rare or unique enemy and take less damage while surrounded."

      %{
        id: "996",
        text: [
          "15% more Damage while [Surrounded]",
          "15% less Damage taken while a single Rare or Unique enemy is in your [Presence]"
        ]
      } ->
        "Gain Glory over time. Deal more damage while surrounded and take less damage near a single rare or unique enemy."

      _ ->
        nil
    end
  end

  defp describe("42416", %{
         source: %{"stats" => stats},
         choice: %{
           id: "41875",
           text: [
             "[Projectile|Projectiles] deal 20% more [Hit] damage to targets in the first 3.5 metres of their movement, scaling down with distance travelled to reach 0% after 7 metres"
           ]
         }
       }) do
    if stats == %{},
      do: "Keep targets within 3.5 metres for the full projectile hit bonus. The bonus fades over distance."
  end

  defp describe("42416", %{
         source: %{"stats" => stats},
         choice: %{
           id: "59542",
           text: [
             "[Projectile|Projectiles] deal 0% more [Hit] damage to targets in the first 3.5 metres of their movement, scaling up with distance travelled to reach 20% after 7 metres"
           ]
         }
       }) do
    if stats == %{},
      do: "Give projectiles room to travel. The hit bonus starts after 3.5 metres and reaches its maximum at 7 metres."
  end

  defp describe(_, _), do: nil
end
