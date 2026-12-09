<?php
/**
 * SEOGhost dev helpers: LOCAL TEST ENVIRONMENT ONLY. Never ship this file.
 *
 * - /seoghost-dev/v1/* simulates client actions (editor save, Yoast bulk editor, plugin switch)
 *   and dumps a post's state. Authentication: standard WordPress Application Password of the
 *   admin (created by dev/playground/blueprint.json, WP_ENVIRONMENT_TYPE=local).
 * - Does nothing unless the site runs with WP_ENVIRONMENT_TYPE = local.
 */

if (!defined('ABSPATH')) {
    exit;
}

if (wp_get_environment_type() !== 'local') {
    return;
}

add_action('rest_api_init', function () {
    $admin_only = function () {
        return get_current_user_id() === 1;
    };

    // Client edit in the block editor: same path as Gutenberg (REST) + _edit_last like post.php.
    register_rest_route('seoghost-dev/v1', '/edit', [
        'methods'             => 'POST',
        'permission_callback' => $admin_only,
        'callback'            => function (WP_REST_Request $r) {
            $id   = (int) $r['post_id'];
            $data = ['ID' => $id];
            foreach (['post_title', 'post_content', 'post_excerpt'] as $f) {
                if (isset($r[$f])) $data[$f] = (string) $r[$f];
            }
            $res = wp_update_post($data, true);
            update_post_meta($id, '_edit_last', 1);
            return ['ok' => !is_wp_error($res)];
        },
    ]);

    // Yoast bulk editor: changes the SEO title meta only (post_modified does not move).
    register_rest_route('seoghost-dev/v1', '/yoast-title', [
        'methods'             => 'POST',
        'permission_callback' => $admin_only,
        'callback'            => function (WP_REST_Request $r) {
            update_post_meta((int) $r['post_id'], '_yoast_wpseo_title', (string) $r['title']);
            return ['ok' => true];
        },
    ]);

    register_rest_route('seoghost-dev/v1', '/plugin', [
        'methods'             => 'POST',
        'permission_callback' => $admin_only,
        'callback'            => function (WP_REST_Request $r) {
            require_once ABSPATH . 'wp-admin/includes/plugin.php';
            $file = (string) $r['plugin'];
            if ($r['active']) {
                $res = activate_plugin($file);
                return ['ok' => !is_wp_error($res)];
            }
            deactivate_plugins($file);
            return ['ok' => true];
        },
    ]);

    // Simulates time passing (legacy fallback test): sets post_modified_gmt directly.
    register_rest_route('seoghost-dev/v1', '/set-modified', [
        'methods'             => 'POST',
        'permission_callback' => $admin_only,
        'callback'            => function (WP_REST_Request $r) {
            global $wpdb;
            $gmt = gmdate('Y-m-d H:i:s', strtotime((string) $r['gmt']));
            $wpdb->update($wpdb->posts, ['post_modified_gmt' => $gmt, 'post_modified' => get_date_from_gmt($gmt)], ['ID' => (int) $r['post_id']]);
            clean_post_cache((int) $r['post_id']);
            return ['ok' => true];
        },
    ]);

    // Removes the 1.0.5 sync metas: makes a post look like it was sent by 1.0.4.
    register_rest_route('seoghost-dev/v1', '/make-legacy', [
        'methods'             => 'POST',
        'permission_callback' => $admin_only,
        'callback'            => function (WP_REST_Request $r) {
            delete_post_meta((int) $r['post_id'], '_seoghost_synced_hash');
            delete_post_meta((int) $r['post_id'], '_seoghost_synced_modified');
            return ['ok' => true];
        },
    ]);

    // Would WordPress auto-install an update of SEOGhost Connector? Optionally sets the setting first.
    register_rest_route('seoghost-dev/v1', '/auto-update', [
        'methods'             => 'POST',
        'permission_callback' => $admin_only,
        'callback'            => function (WP_REST_Request $r) {
            if (isset($r['setting'])) {
                $o = get_option('seoghost_connector_settings', []);
                if ($r['setting'] === 'unset') {
                    unset($o['auto_update']);
                } else {
                    $o['auto_update'] = (int) $r['setting'];
                }
                update_option('seoghost_connector_settings', $o);
            }
            $item = (object) ['plugin' => 'seoghost-connector/seoghost-connector.php'];
            return ['auto_update' => (bool) apply_filters('auto_update_plugin', false, $item)];
        },
    ]);

    register_rest_route('seoghost-dev/v1', '/dump', [
        'methods'             => 'GET',
        'permission_callback' => $admin_only,
        'callback'            => function (WP_REST_Request $r) {
            $id = (int) $r['post_id'];
            clean_post_cache($id);
            $p = get_post($id);
            return [
                'status'        => $p->post_status,
                'title'         => $p->post_title,
                'slug'          => $p->post_name,
                'author'        => (int) $p->post_author,
                'date_gmt'      => $p->post_date_gmt,
                'modified_gmt'  => $p->post_modified_gmt,
                'categories'    => wp_get_post_categories($id, ['fields' => 'names']),
                'thumbnail'     => (int) get_post_thumbnail_id($id),
                'yoast_title'   => get_post_meta($id, '_yoast_wpseo_title', true),
                'synced_hash'   => get_post_meta($id, '_seoghost_synced_hash', true),
                'synced_mod'    => get_post_meta($id, '_seoghost_synced_modified', true),
                'content_head'  => mb_substr($p->post_content, 0, 160),
            ];
        },
    ]);
});
