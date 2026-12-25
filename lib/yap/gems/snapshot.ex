defmodule Yap.Gems.Snapshot do
  use Ecto.Schema

  @primary_key {:revision, :string, autogenerate: false}
  schema "gem_snapshots" do
    field :patch, :string
    field :version, :string
    field :published_at, :utc_datetime
    field :catalogue, :binary
    field :scaling, :map, virtual: true, default: %{}
    field :icons_ready, :boolean, default: false
  end
end
