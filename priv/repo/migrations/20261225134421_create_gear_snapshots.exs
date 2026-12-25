defmodule Yap.Repo.Migrations.CreateGearSnapshots do
  use Ecto.Migration

  def up do
    create table(:gear_snapshots, primary_key: false) do
      add :revision, :string, primary_key: true
      add :version, :string, null: false
      add :patch, :string, null: false
      add :published_at, :utc_datetime, null: false
      add :repoe_revision, :string, null: false
      add :pob_revision, :string
      add :pob_published_at, :utc_datetime
      add :format, :integer, null: false
      add :catalogue, :binary, null: false
      add :image_sources, :binary, null: false
      add :artwork_ready, :boolean, null: false, default: false
    end

    create index(:gear_snapshots, [:patch, :published_at])

    create table(:gear_artwork, primary_key: false) do
      add :sha, :string, primary_key: true
      add :url, :text, null: false
      add :image, :binary, null: false
    end

    create table(:gear_artwork_links, primary_key: false) do
      add :revision,
          references(:gear_snapshots, column: :revision, type: :string, on_delete: :delete_all),
          primary_key: true

      add :path, :text, primary_key: true
      add :sha, references(:gear_artwork, column: :sha, type: :string), null: false
      add :fallback, :boolean, null: false
    end

    flush()
    seed()
  end

  # No HTTP or live importer code during upgrades. The manifest includes
  # outstanding image paths so they can be filled after an offline install.
  defp seed do
    path = Application.app_dir(:yap, "priv/gear/artwork.zip")
    {:ok, entries} = :zip.extract(String.to_charlist(path), [:memory])
    files = Map.new(entries)

    %{"sources" => sources, "versions" => versions} =
      JSON.decode!(Map.fetch!(files, ~c"manifest.json"))

    icons =
      for {sha, url} <- sources do
        image = Map.fetch!(files, String.to_charlist(sha <> ".webp"))

        ^sha =
          :crypto.hash(:sha, ["blob ", to_string(byte_size(image)), 0, image])
          |> Base.encode16(case: :lower)

        %{sha: sha, url: url, image: image}
      end

    repo().insert_all("gear_artwork", icons, log: false)

    for %{"revision" => revision, "paths" => paths, "links" => assignments} = version <- versions do
      file = Application.app_dir(:yap, "priv/gear/#{revision}.json.gz")
      catalogue = File.read!(file)
      %{"revision" => ^revision} = catalogue |> :zlib.gunzip() |> JSON.decode!()
      {:ok, published, 0} = DateTime.from_iso8601(version["published_at"])
      {:ok, supplemented, 0} = DateTime.from_iso8601(version["pob_published_at"])

      metadata = %{
        revision: revision,
        version: version["version"],
        patch: version["patch"],
        published_at: published,
        repoe_revision: version["repoe_revision"],
        pob_revision: version["pob_revision"],
        pob_published_at: supplemented,
        format: version["format"],
        catalogue: catalogue,
        image_sources: paths |> JSON.encode!() |> :zlib.gzip(),
        artwork_ready: map_size(paths) == map_size(assignments)
      }

      repo().insert_all("gear_snapshots", [metadata], log: false)

      links =
        for {path, sha} <- assignments do
          expected = Map.fetch!(paths, path)
          true = is_nil(expected) or expected == sha
          %{revision: revision, path: path, sha: sha, fallback: is_nil(expected)}
        end

      repo().insert_all("gear_artwork_links", links, log: false)
    end
  end

  def down do
    drop table(:gear_artwork_links)
    drop table(:gear_artwork)
    drop table(:gear_snapshots)
  end
end
