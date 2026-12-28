defmodule Yap.Builds.Build do
  use Ecto.Schema
  @primary_key {:id, :binary_id, autogenerate: false}
  schema "builds" do
    belongs_to :user, Yap.Users.User, type: :binary_id
    field :stash_id, :binary_id
    field :revision, :string
    field :sequence, :integer
    field :explore_goals, :map, default: %{}, redact: true
    field :goals_version, :integer, default: 0
    timestamps(type: :utc_datetime_usec)
  end
end
