defmodule Yap.Calculations.Mechanics.Release do
  @moduledoc """
  A rule set is good for exact immutable inputs. An unreviewed patch name
  alone never enables calculations. Only the server can attach a completed
  review. The calculation view is separate from the editor's raw export.
  """
  alias Yap.Calculations.Mechanics.Catalogue
  alias Yap.Calculations.Rules
  alias Yap.{GameData, Gear, Trees}
  alias Yap.Gems.Scaling
  require Logger

  @bundled %{
    "1.0.0" =>
      {"c3f507bf285bbd00527606fc70a527d910cf7a0f", "0b5ccbb3023a3a0ca19f1a23bf42a339c0c6ca00",
       "c5564ae6eab1ff7240c2635016f6c40d7b18f4d4fd8c2f1ebfcb12d12af1a26b"},
    "1.0.1" =>
      {"1a72b08b75823aae3110523a81f164a99511e7e7", "a81cb43314612d1f577f0ad08f413cc8a6f92f64",
       "9a017dce16030c61292d89b6cc24c1371253b3dcc0c8f20989b1207b2e5558ca"}
  }

  @bundled_gear Map.new(@bundled, fn {patch, {_, _, revision}} -> {{patch, revision}, true} end)
  @bundled_gems Map.new(@bundled, fn {patch, {_, revision, _}} -> {revision, patch} end)

  defguard checked(gear)
           when (not is_map_key(gear, :review) and
                   is_map_key(@bundled_gear, {:erlang.map_get("patch", gear), :erlang.map_get("revision", gear)})) or
                  (is_map_key(gear, :review) and gear.review.patch == :erlang.map_get("patch", gear) and
                     gear.review.gear == :erlang.map_get("revision", gear) and gear.review.approved == true)

  def checked?(gear) when checked(gear), do: true
  def checked?(_), do: false

  def baseline("1.0.0"), do: @bundled["1.0.0"]
  def baseline(_), do: @bundled["1.0.1"]
  def bundled?(pin), do: @bundled[pin.patch] == {pin.tree, pin.gems, pin.gear}

  # Standalone evidence tests can read a subset without a Gear catalogue.
  # Never allow that entry point to vouch for a different revision.
  def reference?(patch, nil), do: is_map_key(@bundled, patch)
  def reference?(patch, revisions), do: @bundled[patch] == revisions

  def bound?(%{review: %{tree: tree, gems: gems}} = gear, tree, gems), do: checked?(gear)
  def bound?(%{review: _}, _, _), do: false
  def bound?(gear, tree, gems), do: bundled?(%{patch: gear["patch"], tree: tree, gems: gems, gear: gear["revision"]})

  defp identity(pin), do: {__MODULE__, Rules.version(), pin.patch, pin.tree, pin.gems, pin.gear}

  # Called only by the importer-backed loader, never by speculative scans.
  # Calculation workers keep a single immutable decision for a search.
  def publish(%{review: %{approved: true} = review, pin: pin} = snapshot) do
    :persistent_term.put({__MODULE__, :skills, Rules.version(), pin.gems}, {pin.patch, review.skills})

    :persistent_term.put(
      {__MODULE__, :items, Rules.version(), pin.gear},
      catalogue_review(review)
    )

    :persistent_term.put(identity(pin), review)
    snapshot
  end

  # A complete release with a different foundation cannot change under
  # these immutable IDs. Don't rescan it for each item in a stash.
  def publish(%{validation_required: true, pin: pin, pending: []} = snapshot) do
    :persistent_term.put(identity(pin), :unsupported)
    snapshot
  end

  def publish(snapshot), do: snapshot

  def reviewed_gems?(revision, patch) do
    case :persistent_term.get({__MODULE__, :skills, Rules.version(), revision}, nil) do
      nil -> is_map_key(@bundled_gems, revision) and @bundled_gems[revision] == patch
      {verified, _} -> verified == patch
    end
  end

  # Raw snapshot and tooltip readers still see these rows. Calculations
  # must not accidentally pull a held part back into a cached loadout.
  def allowed(revision, ids) do
    case :persistent_term.get({__MODULE__, :skills, Rules.version(), revision}, nil) do
      nil -> if is_map_key(@bundled_gems, revision), do: ids, else: []
      {_, held} -> Enum.reject(ids, &MapSet.member?(held, &1))
    end
  end

  def socket?(revision, %{"id" => id}) when is_binary(id), do: allowed(revision, [id]) == [id]
  def socket?(_, _), do: false

  def fetch(tree, gear_revision, gem_revision) do
    with {:ok, gear} <- Gear.fetch(gear_revision) do
      bind(tree, gear, gem_revision)
    end
  end

  # A pair of public pickers is not enough. Wait for the corresponding
  # private data and its review before choosing a first revision.
  def available_pair(tree, requested \\ nil) do
    tree.version
    |> GameData.patch()
    |> Gear.pairs()
    |> Enum.find(fn {gear, gems} ->
      requested in [nil, gems] and match?({:ok, _}, fetch(tree, gear, gems))
    end)
  end

  def bind(tree, gear, gems) do
    pin = %{
      patch: gear["patch"],
      tree: tree.revision,
      version: tree.version,
      gear: gear["revision"],
      gems: gems || gear["repoe_revision"],
      grants: gear["repoe_revision"],
      supplement: gear["pob_revision"]
    }

    cond do
      pin.patch != GameData.patch(tree.version) or not match?("1." <> _, pin.patch) ->
        :error

      bundled?(pin) ->
        {:ok, gear}

      true ->
        case :persistent_term.get(identity(pin), nil) || load_review(pin, tree, gear) do
          %{approved: true} = review -> {:ok, Map.put(gear, :review, review)}
          :unsupported -> :error
          _ -> unchanged_equipment(pin, gear, gems)
        end
    end
  end

  # Gear may land before the corresponding picker. Existing plans can
  # still use an equivalent catalogue with the reviewed tree and
  # socket data. Never publish this as a completed release or substitute
  # another revision for missing private grant rows.
  defp unchanged_equipment(pin, gear, requested) do
    with {tree, gems, revision} <- @bundled[pin.patch],
         true <- pin.tree == tree and requested in [nil, gems],
         {:ok, original} <- Gear.fetch(revision),
         true <- gear["format"] in [1, 2],
         true <- equipment_evidence(original) == equipment_evidence(gear) do
      review = %{
        approved: true,
        tree: tree,
        gems: gems,
        gear: pin.gear,
        patch: pin.patch,
        items: MapSet.new(),
        passives: MapSet.new(),
        checked_grants: gems
      }

      {:ok, Map.put(gear, :review, review)}
    else
      _ -> :error
    end
  end

  # Format 2 also preserves candidate lines for future reviews. Only
  # the groups consumed by today's readers can match the bundled proof.
  defp equipment_evidence(gear) do
    keys = Map.keys(Gear.ModifierGroups.reviewed())
    groups = Map.take(gear["unique_modifiers"] || %{}, keys)
    {Map.drop(gear, ~w(revision repoe_revision version format unique_modifiers)), groups}
  end

  # Stash and picker operations have a gear pin but no character. They
  # may read the checked item rules without inheriting a tree decision.
  def for_items(gear) when checked(gear), do: gear

  def for_items(%{"patch" => "1." <> _, "revision" => revision} = gear) do
    case :persistent_term.get({__MODULE__, :items, Rules.version(), revision}, nil) do
      nil ->
        with %{revision: tree_id} <- Enum.find(Trees.versions(), &(GameData.patch(&1.version) == gear["patch"])),
             {:ok, tree} <- Trees.fetch(tree_id),
             {:ok, %{review: review}} <- bind(tree, gear, nil) do
          Map.put(gear, :review, catalogue_review(review))
        else
          _ -> gear
        end

      review ->
        Map.put(gear, :review, review)
    end
  end

  def for_items(gear), do: gear

  defp catalogue_review(review) do
    review
    |> Map.take([:patch, :gear, :approved, :items, :weapons, :daggers])
    |> Map.put(:items, Map.get(review, :catalogue_items, review.items))
  end

  # An older complete revision can be opened on a cold server, even when
  # automatic refresh is disabled. Never cache an incomplete comparison.
  defp load_review(%{grants: revision, gems: revision} = pin, _, _) do
    unless is_nil(pin.supplement) do
      if count = Scaling.inventory()[pin.gems] do
        case Catalogue.load(Map.put(pin, :scaling, count)) do
          %{review: review} -> review
          %{validation_required: true} -> :unsupported
          _ -> nil
        end
      end
    end
  rescue
    error ->
      Logger.warning("Mechanics review unavailable for #{pin.version} (#{inspect(error.__struct__)}).")
      nil
  end

  # A saved build may acquire sockets after its gear has already been
  # pinned, or vice versa. Both releases must pass on this tree first.
  # Recheck the grants against the actual socket data. Never publish a
  # mixed decision for another build using either catalogue on its own.
  defp load_review(pin, tree, gear) do
    with {:ok, checked} <- bind(tree, gear, nil),
         true <- bound?(checked, pin.tree, pin.grants),
         {_, _} <- available_pair(tree, pin.gems),
         {:ok, review} <- Catalogue.recheck_grants(pin, tree, checked) do
      :persistent_term.put(identity(pin), review)
      review
    else
      _ -> nil
    end
  end

  def passive?(%{review: %{passives: held}}, key, hash), do: not MapSet.member?(held, {key, hash})
  def passive?(_, _, _), do: true

  def allocation?(%{review: %{allocation: held}}, state) do
    Enum.all?([state["allocated"] | Map.values(state["sets"] || %{})], fn nodes ->
      Enum.all?(nodes, fn {key, choice} -> key not in held and choice not in held end)
    end)
  end

  def allocation?(_, _), do: true

  def item?(%{review: %{items: held}}, item), do: not MapSet.member?(held, {item["game_id"], item["visual_id"]})
  def item?(gear, _), do: checked?(gear)

  def dagger?(%{review: %{daggers: held}}, id), do: not MapSet.member?(held, id)
  def dagger?(_, _), do: true

  def weapon?(gear, "unique:" <> id) do
    with %{"base" => base} = item when is_binary(base) <- gear["uniques"][id] do
      checked?(gear) and item?(gear, item) and not held_base?(gear, base)
    else
      _ -> false
    end
  end

  def weapon?(gear, "base:" <> key), do: checked?(gear) and not held_base?(gear, key)
  def weapon?(gear, key), do: checked?(gear) and not held_base?(gear, key)

  def held_base?(gear, key),
    do: not dagger?(gear, key) or MapSet.member?(get_in(gear, [:review, :weapons]) || MapSet.new(), key)
end
