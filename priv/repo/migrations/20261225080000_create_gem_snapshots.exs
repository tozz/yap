defmodule Yap.Repo.Migrations.CreateGemSnapshots do
  use Ecto.Migration

  def up do
    create table(:gem_snapshots, primary_key: false) do
      add :revision, :string, primary_key: true
      add :version, :string, null: false
      add :patch, :string, null: false
      add :published_at, :utc_datetime, null: false
      add :catalogue, :binary, null: false
    end

    create index(:gem_snapshots, [:patch, :published_at])
    flush()

    # Each file is a normalized, immutable data release. No network access
    # or live importer code is required to initialize a database.
    for {revision, version, patch, date} <- [
          {"0b5ccbb3023a3a0ca19f1a23bf42a339c0c6ca00", "1.0.0.5.3", "1.0.0",
           ~U[2026-12-23 10:44:17Z]},
          {"a81cb43314612d1f577f0ad08f413cc8a6f92f64", "1.0.1.2.2", "1.0.1",
           ~U[2026-12-24 12:37:58Z]}
        ] do
      repo().insert_all("gem_snapshots", [
        %{
          revision: revision,
          version: version,
          patch: patch,
          published_at: date,
          catalogue: File.read!(Application.app_dir(:yap, "priv/gems/#{revision}.json.gz"))
        }
      ])
    end
  end

  def down, do: drop(table(:gem_snapshots))
end
