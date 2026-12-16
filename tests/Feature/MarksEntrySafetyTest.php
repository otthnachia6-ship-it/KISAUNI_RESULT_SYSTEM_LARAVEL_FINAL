<?php

namespace Tests\Feature;

use App\Models\ExamClassStatus;
use App\Models\Examination;
use App\Models\SchoolClass;
use App\Models\Student;
use App\Models\User;
use App\Services\SchoolService;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Hash;
use Tests\TestCase;

/**
 * Safe marks entry (Dec 2026): the page carries what script.js needs to keep the
 * name column visible, move down with Enter, show the sticky Save bar, warn before
 * leaving with unsaved marks, and save them before the idle sign-out.
 * The behaviour itself runs in the browser; saving still goes through the same form.
 */
class MarksEntrySafetyTest extends TestCase
{
    use RefreshDatabase;

    private User $teacher;
    private SchoolClass $cls;
    private Examination $exam;
    private Student $pupil;

    protected function setUp(): void
    {
        parent::setUp();
        $this->seed(\Database\Seeders\DatabaseSeeder::class);
        $this->cls = SchoolClass::where('standard', 5)->orderBy('id')->first();
        $this->teacher = User::create(['username' => 'tm', 'password' => Hash::make('x'), 'full_name' => 'Teacher M',
            'role' => 'class_teacher', 'class_id' => $this->cls->id, 'active' => 1, 'must_change_password' => 0,
            'created_at' => SchoolService::nowStr()]);
        $this->pupil = Student::create(['reg_no' => 'M1', 'full_name' => 'Asha Juma', 'gender' => 'Female',
            'class_id' => $this->cls->id, 'active' => 1, 'created_at' => SchoolService::nowStr()]);
        Student::create(['reg_no' => 'M2', 'full_name' => 'Hamad Khamis', 'gender' => 'Male',
            'class_id' => $this->cls->id, 'active' => 1, 'created_at' => SchoolService::nowStr()]);
        $this->exam = Examination::first();
    }

    private function page()
    {
        return $this->actingAs($this->teacher)->get(route('marks', ['exam_id' => $this->exam->id, 'class_id' => $this->cls->id]));
    }

    public function test_editable_sheet_has_the_safety_hooks(): void
    {
        $page = $this->page()->assertOk();

        $this->assertMatchesRegularExpression('/id="marksForm"\s+data-marks-editable/', $page->getContent());
        // every box knows its row and subject column, for Enter = next pupil
        $page->assertSee('data-row="0" data-col="0"', false);
        $page->assertSee('data-row="1" data-col="0"', false);
        // the name column is the sticky one (header and every row)
        $page->assertSee('<th class="marks-name">Student Name</th>', false);
        $page->assertSee('<td class="marks-name">Asha Juma', false);
        // the Save button lives in the sticky Save bar
        $page->assertSee('id="marksSaveBar" data-state="clean"', false);
        $page->assertSee('id="marksSaveBtn"', false);
        $page->assertSee('No unsaved changes');
        // the "Leave without saving?" question
        $page->assertSee('id="marksLeaveModal"', false);
        $page->assertSee('Leave without saving');
        $page->assertSee('id="submitReviewBtn"', false);
    }

    public function test_after_saving_the_bar_says_all_changes_saved(): void
    {
        $sub = \Illuminate\Support\Facades\DB::table('class_subjects')->where('class_id', $this->cls->id)->value('subject_id');
        $url = route('marks', ['exam_id' => $this->exam->id, 'class_id' => $this->cls->id]);

        $this->actingAs($this->teacher)->post($url, ["score_{$this->pupil->id}_{$sub}" => '78'])
            ->assertRedirect($url)->assertSessionHas('success', 'Marks saved successfully.');
        $this->actingAs($this->teacher)->get($url)->assertOk()->assertSee('All changes saved · ', false);
        $this->assertDatabaseHas('marks', ['student_id' => $this->pupil->id, 'subject_id' => $sub, 'score' => 78]);
    }

    public function test_locked_sheet_has_no_save_bar_or_leave_question(): void
    {
        ExamClassStatus::create(['exam_id' => $this->exam->id, 'class_id' => $this->cls->id, 'status' => 'submitted']);

        $page = $this->page()->assertOk();
        $page->assertDontSee('data-marks-editable', false);
        $page->assertDontSee('id="marksSaveBar"', false);
        $page->assertDontSee('id="marksLeaveModal"', false);
    }

    public function test_script_has_the_safety_behaviour(): void
    {
        $js = file_get_contents(public_path('js/script.js'));

        $this->assertStringContainsString('function initMarksSafety()', $js);
        $this->assertStringContainsString('"wheel"', $js);               // wheel never changes a mark
        $this->assertStringContainsString('"beforeunload"', $js);        // closing the tab warns
        $this->assertStringContainsString('saveMarksBeforeIdleLogout', $js); // idle sign-out saves first
    }
}
