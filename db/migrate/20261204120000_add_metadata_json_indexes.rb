class AddMetadataJsonIndexes < ActiveRecord::Migration[8.1]
  def change
    add_index :posts, :file_path, name: "index_posts_on_file_path", if_not_exists: true
    add_index :posts, "json_extract(metadata, '$.url_name')", name: "index_posts_on_metadata_url_name", if_not_exists: true
    add_index :posts, "json_extract(metadata, '$.status')", name: "index_posts_on_metadata_status", if_not_exists: true
    add_index :posts, "json_extract(metadata, '$.post_type')", name: "index_posts_on_metadata_post_type", if_not_exists: true
    add_index :posts, "json_extract(metadata, '$.date')", name: "index_posts_on_metadata_date", if_not_exists: true

    add_index :pages, :file_path, name: "index_pages_on_file_path", if_not_exists: true
    add_index :pages, "json_extract(metadata, '$.url_name')", name: "index_pages_on_metadata_url_name", if_not_exists: true
    add_index :pages, "json_extract(metadata, '$.status')", name: "index_pages_on_metadata_status", if_not_exists: true

    add_index :products, "json_extract(metadata, '$.url_name')", name: "index_products_on_metadata_url_name", if_not_exists: true
    add_index :products, "json_extract(metadata, '$.status')", name: "index_products_on_metadata_status", if_not_exists: true

    add_index :documentation, "json_extract(metadata, '$.url_name')", name: "index_documentation_on_metadata_url_name", if_not_exists: true
    add_index :documentation, "json_extract(metadata, '$.status')", name: "index_documentation_on_metadata_status", if_not_exists: true
  end
end
