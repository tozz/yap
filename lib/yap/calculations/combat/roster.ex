defmodule Yap.Calculations.Combat.Roster do
  @moduledoc """
  Identify an ally by its active socket or grant, never its position in
  the guide. A pack takes one companion slot and has its own member count.
  Only persistent, attacking minions with a verifiable count enter the
  attack model. A captured beast needs a measured reservation.
  """
  alias Yap.Calculations.{Grants, Mechanics, Report}
  alias Yap.Calculations.Chains.Validation
  alias Yap.Calculations.Interactions.Context
  alias Yap.Calculations.Mechanics.{Checks, Parameters, UtilitySkills, Values}

  @sockets %{
    "WolfPackPlayer" => :wolves,
    "RhoaMountPlayer" => :rhoa,
    "TameBeastPlayer" => :beast,
    "SummonSkeletalSnipersPlayer" => :snipers,
    "SummonSkeletalBrutesPlayer" => :brutes,
    "SummonSkeletalReaversPlayer" => :reavers,
    "SummonSkeletalArsonistsPlayer" => :arsonists
  }
  @grants %{"SquireCompanionPlayer" => :squire, "SummonAzmerianWolfPlayer" => :azmerian}
  @multiple [:snipers, :brutes, :reavers, :arsonists]
  @actors Map.values(@sockets) ++ Map.values(@grants)
  # Compile the finite field vocabulary once. No external input becomes an atom.
  @keys for actor <- @actors,
            field <- [:base, :ms, :effect, :seconds, :count],
            into: %{},
            do: {{actor, field}, :"#{actor}_#{field}"}
  @fields [:spirit, :beast_spirit, :marked_seconds, :used] ++ Map.values(@keys)
  @sides for key <- @fields, do: {key, :"other_#{key}"}
  def sides, do: @sides

  # With a different grant, rank or unknown budget, the displayed
  # party measurements cannot be used to price this comparison.
  @observations Enum.map(@fields, &Atom.to_string/1)
  def observations(inputs), do: Map.take(inputs, @observations)

  # The measured hit, base interval and effectiveness belong to the
  # original actor. Keep the requested headcount and time in range.
  def without_hits(inputs, ids) do
    fields = for id <- ids, field <- [:base, :ms, :effect], do: to_string(key(id, field))
    Map.drop(inputs, fields)
  end

  def clear_observations(inputs) do
    inputs |> Map.drop(@observations) |> Map.put("spirit", "0")
  end

  def key(id, field), do: Map.fetch!(@keys, {id, field})
  def get(values, actor, field, fallback), do: Map.get(values, key(actor.id, field), fallback)

  def active(%{skills: skills} = ctx) when is_map(skills) do
    if Enum.any?(skills, fn {id, _} -> Map.has_key?(@sockets, id) end) or ctx.cost.companions != [] do
      sockets =
        for row <- Context.ordered_skills(ctx),
            id = @sockets[row.main["id"]],
            :ok == Validation.skill(ctx, row),
            Checks.socket?(ctx.gems[row.key], row.effects),
            actor = socket(ctx, id, row),
            do: actor

      grants =
        for key <- ctx.cost.companions,
            id = @grants[key],
            source = Context.source(ctx, key),
            not Grants.reserves_spirit?(source) or is_nil(ctx.report.blockers[:reservation]),
            actor = grant(ctx, id, source),
            do: actor

      sockets ++ grants
    else
      []
    end
  end

  def active(_), do: []

  defp socket(ctx, id, row) do
    skill = row.main["active_skill"]
    types = skill["types"] || []
    companion = "Companion" in types
    allowed = row.key in ctx.cost.companions

    cond do
      id == :beast and companion and allowed and "Duration" in types ->
        actor(id, row.name, row, 1, true)

      not attack?(skill) ->
        nil

      id in @multiple and is_integer(skeleton_cost(ctx, row)) ->
        actor(id, row.name, row, 1, false)

      id == :wolves and companion and allowed and "CreatesPackCompanion" in types ->
        case Values.value(row.main, "skill_wolf_pack_size", row.rank) do
          n when n in 1..50 -> actor(id, row.name, row, n, true)
          _ -> nil
        end

      id == :rhoa and companion and allowed and "CreatesCompanion" in types ->
        actor(id, row.name, row, 1, true)

      true ->
        nil
    end
  end

  # Caster Skeletons have no attack model. A usable socket can still
  # establish a minimum reservation for a single living member.
  def minimum_reservation(ctx, key) do
    with %{} = row <- Enum.find(Context.ordered_skills(ctx), &(&1.key == key)),
         :ok <- Validation.skill(ctx, row),
         true <- Checks.socket?(ctx.gems[key], row.effects) do
      skeleton_cost(ctx, row)
    else
      _ -> nil
    end
  end

  defp skeleton_cost(ctx, row) do
    types = row.main["active_skill"]["types"] || []
    spirit = row.main["per_level"][to_string(row.rank)]["reservations"]["spirit"]

    if ~w(Persistent CreatesMinion CreatesSkeletonMinion HasReservation MultipleReservation) -- types == [] and
         "Companion" not in types and not Context.skeleton_buff?(ctx, row) and
         Values.constant?(row.main, "is_resummoning_minion", 1) and is_integer(spirit) and spirit > 0 do
      spirit
    end
  end

  defp grant(%{squire: {:ok, squire}} = ctx, :squire, source) do
    if match?(%{recent_damage_percent: _}, Parameters.read(source)) and
         Enum.any?(ctx.input.granted_skills, &Checks.squire?(ctx.input.scaling[&1]["effects"])) do
      actor(:squire, "Squire · " <> squire.name, nil, 1, true)
      |> Map.put(:cold_conversion, squire.cold_conversion)
    end
  end

  defp grant(_, :azmerian, source) do
    if attack?(source["active_skill"]) and Values.constant?(source, "skill_desired_amount_override", 1) do
      actor(:azmerian, source["active_skill"]["display_name"], nil, 1, true)
    end
  end

  defp grant(_, _, _), do: nil

  defp attack?(skill) do
    "Persistent" in (skill["types"] || []) and ~w(Attack Hit) -- (skill["minion_types"] || []) == []
  end

  defp actor(id, name, row, count, companion) do
    source = if row, do: row.key, else: Enum.find_value(@grants, fn {key, grant} -> if grant == id, do: key end)
    %{id: id, name: name, row: row, count: count, companion: companion, source: source}
  end

  def count(%{id: id} = actor, values) when id in @multiple, do: get(values, actor, :count, 1)
  def count(actor, _), do: actor.count

  def allowance(level) when level < 26, do: 30
  def allowance(_), do: 60

  def fields(ctx, roster, default_spirit) do
    spirit = if Context.has?(ctx, :no_spirit), do: 0, else: max(default_spirit, Report.known_spirit(ctx.totals))
    ids = Enum.map(roster, & &1.id)

    shared = [
      if(Context.reserves_spirit?(ctx),
        do: Context.field(:spirit, "Available Spirit", min(spirit, 9999), 0..9999)
      ),
      if(:beast in ids,
        do: Context.field(:beast_spirit, "Captured beast · displayed Spirit (0 if unknown)", 0, 0..9999)
      ),
      if(roster != [] and marks(ctx) != [],
        do: Context.field(:marked_seconds, "Seconds on targets already Marked by you", 0, 0..30)
      ),
      if(:squire in ids, do: Context.field(:used, "Different skills the Squire used in 8 s", 1, 0..8))
    ]

    Enum.reject(shared, &is_nil/1) ++ Enum.flat_map(roster, &fields/1)
  end

  defp fields(%{id: id, name: name, companion: companion}) do
    [
      if(id in @multiple, do: Context.field(key(id, :count), "#{name} · summoned", 1, 1..30)),
      Context.field(key(id, :base), "#{name} · base Physical per hit (0 if unknown)", 0, 0..9_999_999),
      Context.field(key(id, :ms), "#{name} · base ms per hit", 1000, 100..10_000),
      Context.field(key(id, :seconds), "#{name} · seconds attacking", 30, 0..30),
      if(companion, do: Context.field(key(id, :effect), "#{name} · added damage effectiveness (%)", 100, 0..5000))
    ]
    |> Enum.reject(&is_nil/1)
  end

  def marks(ctx) do
    if Context.has?(ctx, :marked_companion_damage) do
      Enum.filter(Context.ordered_skills(ctx), fn row ->
        UtilitySkills.read(row.key, ctx.gems[row.key], row.effects) == :mark and Validation.skill(ctx, row) == :ok
      end)
    else
      []
    end
  end

  def permitted?(ctx), do: Mechanics.companions_allowed?(ctx.report, ctx.cost.companions)
end
