defmodule Yap.Builds do
  @moduledoc "Private plans with an immutable tree pin and append-only edit history."
  import Ecto.Query
  alias Yap.{Repo, Trees}
  alias Yap.Users.Scope
  alias Yap.Builds.{Build, Revision, Plan}
  alias Yap.Trees.Snapshot

  def list(nil), do: []

  def list(%Scope{} = scope) do
    Repo.all(
      from [b, r, t] in current(scope),
        order_by: [desc: b.updated_at],
        select: %{
          id: b.id,
          name: r.plan["name"],
          class: r.plan["class"],
          level: r.plan["level"],
          version: t.version,
          sequence: b.sequence
        }
    )
  end

  def load(nil, _), do: nil

  def load(%Scope{} = scope, id) do
    with {:ok, key} <- Ecto.UUID.cast(id),
         {b, plan, version} <-
           Repo.one(from [b, r, t] in current(scope), where: b.id == ^key, select: {b, r.plan, t.version}) do
      Map.merge(plan, %{"id" => b.id, "sequence" => b.sequence, "revision" => b.revision, "version" => version})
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

  def save(%Scope{} = scope, %{"id" => id, "revision" => sha, "sequence" => seq} = input)
      when is_integer(seq) and seq in 0..2_147_483_646 do
    with {:ok, ^id} <- Ecto.UUID.cast(id),
         {:ok, tree} <- Trees.fetch(sha),
         {:ok, plan} <- Plan.validate(tree, input) do
      next = seq + 1

      Repo.transact(fn ->
        case advance(scope, id, sha, seq, plan["class"]) do
          1 ->
            Repo.insert!(%Revision{build_id: id, sequence: next, plan: plan})
            {:ok, next}

          0 ->
            # Acknowledgement may have been lost during a disconnect.
            case load(scope, id) do
              %{"sequence" => ^next, "revision" => ^sha} = saved ->
                if Map.take(saved, Map.keys(plan)) == plan, do: {:ok, next}, else: {:error, :conflict}

              _ ->
                {:error, :conflict}
            end
        end
      end)
    else
      _ -> {:error, :invalid}
    end
  end

  def save(_, _), do: {:error, :invalid}

  defp advance(scope, id, sha, 0, _) do
    now = DateTime.utc_now(:microsecond)

    {count, _} =
      Repo.insert_all(
        Build,
        [%{id: id, user_id: scope.user.id, revision: sha, sequence: 1, inserted_at: now, updated_at: now}],
        on_conflict: :nothing,
        conflict_target: :id
      )

    count
  end

  defp advance(scope, id, sha, seq, class) do
    query =
      from [b, r] in current(scope),
        where:
          b.id == ^id and b.sequence == ^seq and
            b.revision == ^sha and r.plan["class"] == ^class

    {count, _} = Repo.update_all(query, inc: [sequence: 1], set: [updated_at: DateTime.utc_now(:microsecond)])
    count
  end
end
