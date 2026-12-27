defmodule Yap.Explore.ExclusionList do
  @moduledoc """
  A named, private snapshot of exclusions. Applying one copies its items
  into a plan. The saved list never becomes a live dependency of that plan.
  """
  use Ecto.Schema
  import Ecto.Query
  alias Yap.Builds.Plan
  alias Yap.Repo
  alias Yap.Users.Scope

  @derive {Inspect, only: [:id]}
  @primary_key {:id, :binary_id, autogenerate: true}
  schema "item_exclusion_lists" do
    field :user_id, :binary_id
    field :gear_revision, :string
    field :name, :string
    field :items, {:array, :string}
    timestamps(type: :utc_datetime_usec, updated_at: false)
  end

  def list(%Scope{user: %{id: owner}}) when is_binary(owner) do
    Repo.all(
      from(l in __MODULE__,
        where: l.user_id == ^owner,
        order_by: fragment("lower(?)", l.name),
        select: %{id: l.id, name: l.name, count: fragment("cardinality(?)", l.items)}
      ),
      log: false
    )
  end

  def list(_), do: []

  def save(%Scope{user: %{id: owner}}, picker, availability, name) when is_binary(owner) and is_binary(name) do
    ids = Enum.sort(availability.excluded)
    name = name |> String.trim() |> String.normalize(:nfc)

    cond do
      ids == [] or availability.unresolved != [] or not Enum.all?(ids, &Map.has_key?(picker.items, &1)) ->
        {:error, :invalid}

      not Plan.valid_name?(name) or not Regex.match?(~r/[^\p{White_Space}\p{Cc}\p{Cf}]/u, name) ->
        {:error, :list_name}

      true ->
        %__MODULE__{user_id: owner, gear_revision: picker.revision, name: name, items: ids}
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.unique_constraint(:name, name: :item_exclusion_owner_name)
        |> Repo.insert(log: false)
        |> case do
          {:ok, list} -> {:ok, list.id}
          {:error, _} -> {:error, :duplicate_list}
        end
    end
  end

  def save(_, _, _, _), do: {:error, :invalid}

  def fetch(scope, id) do
    with {:ok, query} <- owned(scope, id),
         %__MODULE__{} = list <- Repo.one(query, log: false) do
      {:ok, list}
    else
      _ -> {:error, :missing_list}
    end
  end

  def delete(scope, id) do
    with {:ok, query} <- owned(scope, id),
         {1, _} <- Repo.delete_all(query, log: false) do
      :ok
    else
      _ -> {:error, :missing_list}
    end
  end

  defp owned(%Scope{user: %{id: owner}}, id) when is_binary(owner) and is_binary(id) do
    with {:ok, key} <- Ecto.UUID.cast(id) do
      {:ok, from(l in __MODULE__, where: l.user_id == ^owner and l.id == ^key)}
    end
  end

  defp owned(_, _), do: :error
end
