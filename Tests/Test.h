#ifndef DA_TEST_H
#define DA_TEST_H
#include <stdio.h>
#include <stdlib.h>
static unsigned long checks;
#define CHECK(cond)                                                                                     \
    do {                                                                                                \
        ++checks;                                                                                       \
        if (!(cond)) {                                                                                  \
            fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond);                             \
            exit(1);                                                                                    \
        }                                                                                               \
    } while (0)
#define OK(expr) CHECK((expr) == 0)
#define REJECT(expr) CHECK((expr) != 0)
#endif
