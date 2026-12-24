defmodule Yap.Trees.Snapshot do
  use Ecto.Schema

  @primary_key {:revision, :string, autogenerate: false}
  schema "tree_snapshots" do
    field :version, :string
    field :published_at, :utc_datetime
    field :graph, :binary
    field :skills, :binary
  end
end
