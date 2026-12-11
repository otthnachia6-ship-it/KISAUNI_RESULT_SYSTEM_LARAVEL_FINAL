@extends('maintenance.layout')

@section('head')
    <meta http-equiv="refresh" content="60">
@endsection
@section('title', 'Scheduled maintenance')
@section('status', 'Scheduled Maintenance')

@section('english')
    <h1>System Under Maintenance</h1>
    <p>This system is temporarily unavailable while scheduled maintenance is carried out on the server. Service will be restored shortly.</p>
    <p>Please try again in a few minutes. Thank you for your patience.</p>
@endsection

@section('safe')
    <strong>Your data is safe.</strong> Student records, examination results and user accounts have not been changed.
@endsection

@section('footer')
    This page refreshes automatically every minute.
@endsection
