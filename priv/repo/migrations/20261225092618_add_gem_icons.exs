defmodule Yap.Repo.Migrations.AddGemIcons do
  use Ecto.Migration
  import Ecto.Query

  def up do
    alter table(:gem_snapshots) do
      add :icons_ready, :boolean, null: false, default: false
    end

    create table(:gem_icons, primary_key: false) do
      add :sha, :string, primary_key: true
      add :url, :text, null: false
      add :image, :binary, null: false
    end

    create table(:gem_icon_links, primary_key: false) do
      add :revision,
          references(:gem_snapshots, column: :revision, type: :string, on_delete: :delete_all),
          primary_key: true

      add :gem, :string, primary_key: true
      add :sha, references(:gem_icons, column: :sha, type: :string), null: false
    end

    flush()

    # Each file appears once in the offline seed, including across patches.
    path = Application.app_dir(:yap, "priv/gems/artwork.zip")
    {:ok, entries} = :zip.extract(String.to_charlist(path), [:memory])
    files = Map.new(entries)

    %{"sources" => sources, "revisions" => revisions} =
      files |> Map.fetch!(~c"manifest.json") |> JSON.decode!()

    icons =
      for {sha, url} <- sources do
        image = Map.fetch!(files, String.to_charlist(sha <> ".webp"))

        ^sha =
          :crypto.hash(:sha, ["blob ", to_string(byte_size(image)), 0, image])
          |> Base.encode16(case: :lower)

        %{sha: sha, url: url, image: image}
      end

    repo().insert_all("gem_icons", icons, log: false)

    for {revision, assignments} <- revisions do
      links = for {gem, sha} <- assignments, do: %{revision: revision, gem: gem, sha: sha}
      repo().insert_all("gem_icon_links", links, log: false)

      repo().update_all(from(s in "gem_snapshots", where: s.revision == ^revision),
        set: [icons_ready: true]
      )
    end
  end

  def down do
    drop table(:gem_icon_links)
    drop table(:gem_icons)

    alter table(:gem_snapshots) do
      remove :icons_ready
    end
  end
end
