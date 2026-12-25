#pragma once

// 只用于数组，不能传入已退化为指针的参数
#define ARRAY_LEN(arr) (sizeof(arr) / sizeof((arr)[0]))
