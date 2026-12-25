defmodule Yap.Repo.Migrations.CreateBuildShares do
  use Ecto.Migration

  def change do
    create table(:build_shares, primary_key: false) do
      add :token, :string, primary_key: true
      add :fingerprint, :binary, null: false
      add :revision, references(:tree_snapshots, type: :string, column: :revision), null: false
      add :sequence, :integer, null: false
      add :plan, :map, null: false
      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:build_shares, [:fingerprint])
  end
end
