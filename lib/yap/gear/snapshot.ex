defmodule Yap.Gear.Snapshot do
  use Ecto.Schema

  @primary_key {:revision, :string, autogenerate: false}
  schema "gear_snapshots" do
    field :patch, :string
    field :version, :string
    field :published_at, :utc_datetime
    field :repoe_revision, :string
    field :pob_revision, :string
    field :pob_published_at, :utc_datetime
    field :format, :integer
    field :catalogue, :binary
    field :image_sources, :binary
    field :artwork_ready, :boolean, default: false
  end

  @format 2

  # Git timestamps have one-second precision. Match the database's
  # ordering even if two releases arrive in opposite discovery orders.
  def order_key(meta), do: {DateTime.to_unix(meta.published_at), meta.revision}

  def new(release, supplement) do
    repoe = release.revision
    pob = supplement && supplement.revision

    unless Yap.GameData.valid_sha?(repoe) and (is_nil(pob) or Yap.GameData.valid_sha?(pob)) do
      raise ArgumentError, "Invalid source revision"
    end

    revision =
      :crypto.hash(:sha256, "gear/#{@format}/#{repoe}/#{pob}")
      |> Base.encode16(case: :lower)

    %__MODULE__{
      revision: revision,
      version: release.version,
      patch: release.patch,
      published_at: release.published_at,
      repoe_revision: repoe,
      pob_revision: pob,
      pob_published_at: supplement && supplement.published_at,
      format: @format
    }
  end

  def metadata(snapshot) do
    Map.take(snapshot, [
      :revision,
      :version,
      :patch,
      :published_at,
      :repoe_revision,
      :pob_revision,
      :pob_published_at,
      :format
    ])
  end
end
