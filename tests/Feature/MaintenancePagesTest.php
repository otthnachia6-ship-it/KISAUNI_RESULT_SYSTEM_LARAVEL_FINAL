<?php

namespace Tests\Feature;

use Illuminate\Foundation\Testing\RefreshDatabase;
use Tests\TestCase;

/**
 * The two pages shown while the site is switched off with `artisan down`.
 * Their own markup is fully static. Every view in this app passes through the
 * global view composer in AppServiceProvider, which reads the settings table,
 * so the tests need the test database (RefreshDatabase). On the live site the
 * page is prerendered once by `artisan down --render=...` and then served from
 * a file, so visitors never touch the database while it is switched off.
 */
class MaintenancePagesTest extends TestCase
{
    use RefreshDatabase;

    public function test_pages_embed_the_real_uploaded_school_logo(): void
    {
        // The live school logo is an upload (uploads/logo_<time>.jpeg) served by the app,
        // which is down during maintenance: the page must carry the image inside itself.
        $dir = storage_path('app/uploads');
        @mkdir($dir, 0755, true);
        $name = 'logo_test_' . uniqid() . '.jpeg';
        $bytes = "\xFF\xD8\xFF\xE0" . str_repeat('kisauni-logo-bytes', 20) . "\xFF\xD9";
        file_put_contents("{$dir}/{$name}", $bytes);
        \App\Models\Setting::set('logo_path', "uploads/{$name}");

        try {
            foreach (['maintenance.updating', 'maintenance.suspended'] as $view) {
                $html = view($view)->render();
                $this->assertStringContainsString('src="data:image/jpeg;base64,' . base64_encode($bytes) . '"', $html, $view);
                $this->assertStringNotContainsString('/media/', $html, $view);
            }
        } finally {
            @unlink("{$dir}/{$name}");
        }

        // Missing upload: falls back to the bundled logo, still embedded.
        \App\Models\Setting::set('logo_path', 'uploads/does-not-exist.png');
        $this->assertStringContainsString('src="data:image/png;base64,', view('maintenance.updating')->render());
    }

    public function test_updating_page_renders_in_english(): void
    {
        $html = view('maintenance.updating')->render();

        $this->assertStringContainsString('System Under Maintenance', $html);
        $this->assertStringContainsString('Your data is safe.', $html);
        $this->assertStringContainsString('KISAUNI PRIMARY SCHOOL', $html);
    }

    public function test_suspended_page_renders_in_english(): void
    {
        $html = view('maintenance.suspended')->render();

        $this->assertStringContainsString('System Temporarily Unavailable', $html);
        $this->assertStringContainsString('All school data is safe', $html);
    }

    public function test_pages_are_english_only_and_neutral(): void
    {
        // Approved wording (Dec 2026): English only, no time hint, nothing about
        // hosting, domains, renewals or payments on the pages school users see.
        foreach (['maintenance.updating', 'maintenance.suspended'] as $name) {
            $html = strtolower(view($name)->render());
            foreach (['matengenezo', 'imesimamishwa', 'mawasiliano', 'hosting', 'domain', 'renewal', 'malipo'] as $word) {
                $this->assertStringNotContainsString($word, $html, "{$name} must not mention '{$word}'");
            }
        }
    }

    public function test_support_contact_is_shown_only_when_configured(): void
    {
        foreach (['maintenance.updating', 'maintenance.suspended'] as $name) {
            config(['kisauni.support_contact' => null]);
            $this->assertStringNotContainsString('Contact:', view($name)->render());

            config(['kisauni.support_contact' => '+255 700 000 000']);
            $html = view($name)->render();
            $this->assertStringContainsString('Contact:', $html);
            $this->assertStringContainsString('+255 700 000 000', $html);
        }
    }

    public function test_pages_contain_no_form_or_template_leftovers(): void
    {
        foreach (['maintenance.updating', 'maintenance.suspended'] as $name) {
            $html = view($name)->render();
            $this->assertStringNotContainsString('csrf', strtolower($html));
            $this->assertStringNotContainsString('{{', $html);
        }
    }
}
