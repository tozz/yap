defmodule Yap.Repo.Migrations.CreateBuildsAndRevisions do
  use Ecto.Migration

  def up do
    create table(:tree_snapshots, primary_key: false) do
      add :revision, :string, primary_key: true
      add :version, :string, null: false
      add :published_at, :utc_datetime, null: false
      add :graph, :binary, null: false
      add :skills, :binary, null: false
    end

    create table(:builds, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :user_id, references(:users, type: :binary_id, on_delete: :delete_all), null: false
      add :revision, references(:tree_snapshots, type: :string, column: :revision), null: false
      add :sequence, :integer, null: false
      timestamps(type: :utc_datetime_usec)
    end

    create index(:builds, [:user_id, :updated_at])

    create table(:build_revisions, primary_key: false) do
      add :build_id, references(:builds, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :sequence, :integer, primary_key: true
      add :plan, :map, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    flush()

    # Seed with frozen, already normalized exports. No network or evolving
    # importer code is required to migrate a fresh database.
    for {sha, version, date} <- [
          {"1a72b08b75823aae3110523a81f164a99511e7e7", "1.0.1", ~U[2026-12-23 21:32:56Z]},
          {"c3f507bf285bbd00527606fc70a527d910cf7a0f", "1.0.0c", ~U[2026-12-17 03:02:03Z]}
        ] do
      base = Application.app_dir(:yap, "priv/trees/#{sha}")

      repo().insert_all("tree_snapshots", [
        %{
          revision: sha,
          version: version,
          published_at: date,
          graph: File.read!(base <> ".json.gz"),
          skills: File.read!(base <> "-skills.webp")
        }
      ])
    end
  end

  def down do
    drop table(:build_revisions)
    drop table(:builds)
    drop table(:tree_snapshots)
  end
end
