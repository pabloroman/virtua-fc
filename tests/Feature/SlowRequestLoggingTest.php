<?php

namespace Tests\Feature;

use Illuminate\Support\Facades\Log;
use Illuminate\Support\Facades\Route;
use Tests\TestCase;

class SlowRequestLoggingTest extends TestCase
{
    protected function setUp(): void
    {
        parent::setUp();

        Route::get('/slow-request-test/{seconds}', function (int $seconds) {
            $this->travel($seconds)->seconds();

            return 'ok';
        });
    }

    public function test_slow_request_is_logged_with_its_route_pattern(): void
    {
        Log::spy();

        $this->get('/slow-request-test/2?token=secret')->assertOk();

        Log::shouldHaveReceived('warning')->once()->withArgs(
            fn (string $message, array $context) => $message === 'Slow request'
                && $context['method'] === 'GET'
                && $context['route'] === 'slow-request-test/{seconds}'
                && $context['status'] === 200
                && $context['duration_ms'] >= 2000
                && ! str_contains(json_encode($context), 'secret')
        );
    }

    public function test_fast_request_is_not_logged(): void
    {
        Log::spy();

        $this->get('/slow-request-test/0')->assertOk();

        Log::shouldNotHaveReceived('warning');
    }
}
