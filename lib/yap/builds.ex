defmodule Yap.Builds do
  @moduledoc "Private plans with an immutable tree pin and append-only edit history."
  import Ecto.Query
  alias Yap.{Repo, Trees}
  alias Yap.Users.Scope
  alias Yap.Stash.Season
  alias Yap.Builds.{Build, Plan, Revision, Share}
  alias Yap.Trees.Snapshot

  def list(nil), do: []

  def list(%Scope{} = scope) do
    Repo.all(
      from [b, r, t] in current(scope),
        join: s in Season,
        on: s.id == b.stash_id and s.user_id == b.user_id,
        order_by: [desc: b.updated_at],
        select: %{
          id: b.id,
          name: r.plan["name"],
          stash_id: s.id,
          stash_name: s.name,
          gear_revision: r.plan["gear_revision"],
          class: r.plan["class"],
          milestones: coalesce(fragment("jsonb_array_length(?)", r.plan["milestones"]), 0),
          version: t.version,
          sequence: b.sequence
        }
    )
  end

  def load(nil, _), do: nil

  def load(%Scope{} = scope, id) do
    with {plan, _, _} <- load_for_explore(scope, id), do: plan
  end

  # Private Explore settings stay on the account record. Never merge
  # them into a plan, even when loading it for its owner.
  @doc false
  def load_for_explore(%Scope{} = scope, id) do
    with {:ok, key} <- Ecto.UUID.cast(id),
         {b, plan, version} <-
           Repo.one(from [b, r, t] in current(scope), where: b.id == ^key, select: {b, r.plan, t.version}) do
      saved = Map.merge(plan, %{"id" => b.id, "sequence" => b.sequence, "revision" => b.revision, "version" => version})
      {saved, b.explore_goals, b.goals_version}
    else
      _ -> nil
    end
  end

  defp current(scope) do
    from b in Build,
      join: r in Revision,
      on: r.build_id == b.id and r.sequence == b.sequence,
      join: t in Snapshot,
      on: t.revision == b.revision,
      where: b.user_id == ^scope.user.id
  end

  def save(scope, input), do: write(scope, input, nil)

  # Only an internal copy operation can choose an existing stash. A plan or
  # an imported guide never supplies private inventory metadata.
  @doc false
  def save_copy(scope, %{"sequence" => 0} = plan, id) when is_binary(id), do: write(scope, plan, id)

  defp write(%Scope{} = scope, %{"id" => id, "revision" => sha, "sequence" => seq} = input, stash_id)
       when is_integer(seq) and seq in 0..2_147_483_646 do
    with {:ok, ^id} <- Ecto.UUID.cast(id),
         {:ok, tree} <- Trees.fetch(sha),
         {:ok, plan} <- Plan.validate(tree, input) do
      next = seq + 1

      save_transaction(scope, seq, fn ->
        case advance(scope, id, sha, seq, plan, stash_id) do
          1 ->
            # SQL parameter logging bypasses Phoenix's filtering of note text.
            Repo.insert!(%Revision{build_id: id, sequence: next, plan: plan}, log: false)
            {:ok, next}

          0 ->
            # Acknowledgement may have been lost during a disconnect.
            case load(scope, id) do
              %{"sequence" => ^next, "revision" => ^sha} = saved ->
                if Map.drop(saved, ~w(id sequence revision version)) == plan and same_stash?(scope, id, stash_id) do
                  {:ok, next}
                else
                  {:error, :conflict}
                end

              _ ->
                {:error, :conflict}
            end
        end
      end)
    else
      _ -> {:error, :invalid}
    end
  end

  defp write(_, _, _), do: {:error, :invalid}

  defp same_stash?(_, _, nil), do: true
  defp same_stash?(scope, id, stash_id), do: match?(%Season{id: ^stash_id}, Season.for_build(scope, id))

  defp save_transaction(scope, 0, fun), do: Season.transact(scope, fun)
  defp save_transaction(_, _, fun), do: Repo.transact(fun)

  @doc "Publish exactly the acknowledged account revision. Never trust a client copy of it."
  def share(scope, id, sequence, include_notes \\ false)

  def share(%Scope{} = scope, id, sequence, include_notes) when is_integer(sequence) and is_boolean(include_notes) do
    case load(scope, id) do
      %{"sequence" => ^sequence} = saved -> publish({:account, scope.user.id}, saved, include_notes)
      _ -> {:error, :conflict}
    end
  end

  def share(_, _, _, _), do: {:error, :invalid}

  @doc "Publish a device snapshot without reading or writing any account builds."
  def share_device(scope, id, input, include_notes \\ false)

  def share_device(_scope, id, %{"id" => id, "sequence" => seq, "revision" => _} = input, include_notes)
      when is_integer(seq) and seq in 1..2_147_483_647 and is_boolean(include_notes) do
    case Ecto.UUID.cast(id) do
      {:ok, ^id} -> publish(:device, input, include_notes)
      _ -> {:error, :invalid}
    end
  end

  def share_device(_, _, _, _), do: {:error, :invalid}

  defp publish(source, %{"id" => id, "sequence" => seq, "revision" => sha} = input, include_notes) do
    with {:ok, tree} <- Trees.fetch(sha),
         {:ok, saved} <- Plan.validate(tree, input) do
      plan = if include_notes, do: saved, else: Plan.without_notes(saved)

      # Repeated clicks and retries after a lost reply reuse the same random link.
      key = :erlang.term_to_binary({source, id, seq, sha, plan}, [:deterministic])
      fingerprint = :crypto.hash(:sha256, key)
      token = Base.url_encode64(:crypto.strong_rand_bytes(24), padding: false)

      Repo.insert!(
        %Share{token: token, fingerprint: fingerprint, revision: sha, sequence: seq, plan: plan},
        log: false,
        on_conflict: :nothing,
        conflict_target: :fingerprint
      )

      {:ok, Repo.one!(from s in Share, where: s.fingerprint == ^fingerprint, select: s.token)}
    else
      _ -> {:error, :invalid}
    end
  end

  @doc "Resolve a read-only link without exposing the private build ID or revision history."
  def shared(_scope, token) when is_binary(token) and byte_size(token) == 32 do
    with true <- Regex.match?(~r/\A[A-Za-z0-9_-]{32}\z/, token),
         {s, version} <-
           Repo.one(
             from s in Share,
               join: t in Snapshot,
               on: t.revision == s.revision,
               where: s.token == ^token,
               select: {s, t.version}
           ) do
      Map.merge(s.plan, %{
        "id" => "share-" <> token,
        "sequence" => s.sequence,
        "revision" => s.revision,
        "version" => version
      })
    else
      _ -> nil
    end
  end

  def shared(_, _), do: nil

  defp advance(scope, id, sha, 0, _, stash_id) do
    stash = if is_nil(stash_id), do: Season.active(scope), else: Season.find(scope, stash_id)

    case stash do
      nil -> 0
      %Season{} -> insert(scope, id, sha, stash.id)
    end
  end

  defp advance(scope, id, sha, seq, plan, nil), do: update(scope, id, sha, seq, plan)

  defp insert(scope, id, sha, stash_id) do
    now = DateTime.utc_now(:microsecond)

    {count, _} =
      Repo.insert_all(
        Build,
        [
          %{
            id: id,
            user_id: scope.user.id,
            stash_id: stash_id,
            revision: sha,
            sequence: 1,
            inserted_at: now,
            updated_at: now
          }
        ],
        on_conflict: :nothing,
        conflict_target: :id
      )

    count
  end

  defp update(scope, id, sha, seq, plan) do
    class = plan["class"]

    query =
      from [b, r] in current(scope),
        where:
          b.id == ^id and b.sequence == ^seq and
            b.revision == ^sha and r.plan["class"] == ^class

    # Each pin can be acquired or dropped independently. Changing a
    # catalogue still used by a snapshot requires an upgraded copy.
    query =
      case plan["gem_revision"] do
        nil ->
          query

        revision ->
          from [_, r] in query, where: is_nil(r.plan["gem_revision"]) or r.plan["gem_revision"] == ^revision
      end

    query =
      case plan["gear_revision"] do
        nil ->
          query

        revision ->
          from [_, r] in query, where: is_nil(r.plan["gear_revision"]) or r.plan["gear_revision"] == ^revision
      end

    {count, _} = Repo.update_all(query, inc: [sequence: 1], set: [updated_at: DateTime.utc_now(:microsecond)])
    count
  end
end
