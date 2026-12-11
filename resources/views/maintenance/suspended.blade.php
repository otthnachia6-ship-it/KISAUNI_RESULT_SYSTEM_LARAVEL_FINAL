@extends('maintenance.layout')

@section('title', 'Service unavailable')
@section('accent', '#d97706')
@section('accent_soft', '#fef3c7')
@section('accent_ink', '#92400e')
@section('status', 'Service Renewal Required')

@section('english')
    <h1>System Temporarily Unavailable</h1>
    <p>Access to this system is currently paused because the hosting service that keeps it online is due for renewal.</p>
    <p>Service will be restored as soon as the renewal has been completed.</p>
@endsection

@section('safe')
    <strong>All school data is safe</strong> and will be fully available again once the service is restored.
@endsection

@section('footer')
    Kisauni Result System
@endsection
