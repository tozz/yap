defmodule Yap.Stash.Season do
  @moduledoc """
  Private equipment boundaries. Standard is permanent. At any time one stash
  is the default for new builds. Other seasonal stashes remain usable archives.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Yap.Builds.Build
  alias Yap.Repo
  alias Yap.Users.{Scope, User}

  @primary_key {:id, :binary_id, autogenerate: true}
  @derive {Inspect, only: [:id, :active, :standard]}
  schema "equipment_stashes" do
    field :user_id, :binary_id
    field :name, :string
    field :active, :boolean, default: false
    field :standard, :boolean, default: false
    timestamps(type: :utc_datetime_usec)
  end

  # Take one lock before touching any build or equipment rows. This also covers
  # first inserts, where SELECT FOR UPDATE on a collection would lock nothing.
  # Searches and calculations run outside these short write transactions.
  def transact(%Scope{user: %{id: owner}}, fun) when is_binary(owner) do
    Repo.transact(fn ->
      case Repo.one(from u in User, where: u.id == ^owner, select: u.id, lock: "FOR NO KEY UPDATE") do
        ^owner -> fun.()
        nil -> {:error, :unavailable}
      end
    end)
  end

  def transact(_, _), do: {:error, :unavailable}

  # Publish only after a stash action commits. The signal carries no items,
  # build names or assignments. Each tab reloads its own scoped inventory.
  def subscribe(%Scope{user: %{id: owner}}), do: Phoenix.PubSub.subscribe(Yap.PubSub, "stash:#{owner}")

  def notify({:ok, _} = result, %Scope{user: %{id: owner}}) do
    Phoenix.PubSub.broadcast_from(Yap.PubSub, self(), "stash:#{owner}", :stash_changed)
    result
  end

  def notify(error, _), do: error

  def list(%Scope{user: %{id: owner}} = scope) when is_binary(owner) do
    case all(scope) do
      [] -> initialize(scope)
      rows -> rows
    end
  end

  def list(_), do: []

  defp all(scope) do
    Repo.all(
      from s in __MODULE__,
        where: s.user_id == ^scope.user.id,
        order_by: [desc: s.active, desc: s.standard, desc: s.inserted_at, asc: s.id]
    )
  end

  # New accounts have no equipment until the first private planner action.
  # Check again under the account lock in case another tab just got here.
  defp initialize(scope) do
    result =
      transact(scope, fn ->
        case all(scope) do
          [] ->
            season = Repo.insert!(%__MODULE__{user_id: scope.user.id, name: "Season 1", active: true})
            standard = Repo.insert!(%__MODULE__{user_id: scope.user.id, name: "Standard", standard: true})
            {:ok, [season, standard]}

          rows ->
            {:ok, rows}
        end
      end)

    case result do
      {:ok, rows} -> rows
      _ -> []
    end
  end

  def active(scope), do: List.first(list(scope))

  def find(%Scope{user: %{id: owner}}, id) when is_binary(owner) and is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, key} -> Repo.one(from s in __MODULE__, where: s.user_id == ^owner and s.id == ^key)
      :error -> nil
    end
  end

  def find(_, _), do: nil

  def for_build(%Scope{user: %{id: owner}}, id) when is_binary(owner) and is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, key} ->
        Repo.one(
          from b in Build,
            join: s in __MODULE__,
            on: s.id == b.stash_id and s.user_id == b.user_id,
            where: b.id == ^key and b.user_id == ^owner,
            select: s
        )

      :error ->
        nil
    end
  end

  def for_build(_, _), do: nil
end
