defmodule Yap.Repo.Migrations.TrackGemIconSources do
  use Ecto.Migration

  def up do
    alter table(:gem_icon_links) do
      add :fallback_url, :text
    end

    # Only the bundled catalogues have a complete record of which source
    # supplied each image. A blob may have been reused from a different URL
    # by any other revision, so leave those links out of the URL cache.
    execute """
    UPDATE gem_icon_links AS link
       SET fallback_url = icon.url
      FROM gem_icons AS icon
     WHERE link.sha = icon.sha
       AND icon.url LIKE 'https://cdn.poe2db.tw/%'
       AND link.revision IN ('0b5ccbb3023a3a0ca19f1a23bf42a339c0c6ca00',
                             'a81cb43314612d1f577f0ad08f413cc8a6f92f64')
    """
  end

  def down do
    alter table(:gem_icon_links) do
      remove :fallback_url
    end
  end
end
