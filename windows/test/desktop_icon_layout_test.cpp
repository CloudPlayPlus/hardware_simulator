#include "../desktop_icon_layout.cpp"
#include <iostream>
#include <stdexcept>

#define CHECK(value) do { if (!(value)) throw std::runtime_error(#value); } while (0)

int main() {
    using namespace desktop_icons;
    Desktop physical;
    physical.spacing = {80, 80};
    physical.items[L"a"].position = {10, 10};
    physical.items[L"b"].position = {8, 90};
    physical.items[L"removed"].position = {90, 10};
    physical.items[L"c"].position = {90, 90};
    const auto saved = Ordered(physical);
    CHECK(saved[0].key == L"a" && saved[1].key == L"b");
    Desktop target;
    target.spacing = {100, 100};
    target.work = {0, 0, 200, 200};
    target.items[L"new"].position = {110, 110};
    target.items[L"c"].position = {10, 10};
    target.items[L"b"].position = {110, 10};
    target.items[L"a"].position = {10, 110};
    const auto ordered = Plan(saved, target, false);
    CHECK(ordered.size() == 4 && ordered[3].key == L"new");
    CHECK(ordered[0].key == L"a" && SamePoint(ordered[0].position, {10, 10}));
    CHECK(ordered[1].key == L"b" && SamePoint(ordered[1].position, {10, 110}));
    CHECK(ordered[2].key == L"c" && SamePoint(ordered[2].position, {110, 10}));
    const auto restored = Plan(saved, target, true);
    CHECK(restored.size() == 3 && SamePoint(restored[1].position, {8, 90}));
    target.items[L"a"].position = target.items[L"c"].position;
    target.items[L"b"].position.x = 400;
    CHECK(SamePlan(ordered, Plan(saved, target, false)));
    // 全部位置均合法但分散，任务栏占了左侧和顶部的工作区。
    target.work = {50, 30, 1050, 330};
    target.items[L"a"].position = {560, 240};
    target.items[L"b"].position = {260, 140};
    target.items[L"c"].position = {760, 240};
    target.items[L"new"].position = {960, 140};
    auto compact = Plan(saved, target, false);
    CHECK(compact.size() == 4);
    CHECK(compact[0].key == L"a" && SamePoint(compact[0].position, {60, 40}));
    CHECK(compact[1].key == L"b" && SamePoint(compact[1].position, {60, 140}));
    CHECK(compact[2].key == L"c" && SamePoint(compact[2].position, {60, 240}));
    CHECK(compact[3].key == L"new" && SamePoint(compact[3].position, {160, 40}));
    std::cout << "desktop icon order and restore passed\n";
}
